# Análisis de Base de Datos (MySQL 8), Caché/Deduplicación (Redis 7 AOF) y Evidencias de Calidad — Sprint 2

| Metadato | Detalle |
| :--- | :--- |
| **Proyecto** | Sistema Transaccional de Respuesta Rápida para el Empadronamiento en Zonas de Emergencia |
| **Sprint** | Sprint 2 — Persistencia Relacional, Deduplicación en Memoria, Caché y Verificación Automatizada |
| **Drivers y ADRs Evaluados** | `DA01` (Rendimiento), `DA03` (Integridad), `DA04` (Disponibilidad), `AC01`–`AC06`, `ADR-001`–`ADR-004` |

---

## 1. Análisis Técnico de Base de Datos Relacional (`MySQL 8 - InnoDB`)

### 1.1. Segunda Barrera de Integridad: Índice Físico `UNIQUE (dni)`
En escenarios de emergencia donde miles de brigadistas empadronan simultáneamente bajo conectividad inestable (`RC07`), la integridad del padrón consolidado (`AC03`: *0 duplicados persistidos*) no puede depender únicamente de validaciones en la capa de aplicación (`SELECT COUNT(*) WHERE dni = ?`), ya que dos transacciones concurrentes sufrirían condiciones de carrera (*Race Conditions* / *Time-of-Check to Time-of-Use*).

Para garantizar integridad absoluta a nivel de motor de almacenamiento, la migración [2026_10_01_000003_create_damnificados_table.php](../../database/migrations/2026_10_01_000003_create_damnificados_table.php) define un índice único B-Tree sobre la columna `dni`:

```sql
CREATE TABLE `damnificados` (
    `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
    `dni` CHAR(8) NOT NULL COMMENT 'Clave única física anti-duplicados (RF03, AC03)',
    `nombres` VARCHAR(120) NOT NULL,
    `apellidos` VARCHAR(120) NOT NULL,
    `zona_id` BIGINT UNSIGNED NOT NULL,
    `danos_materiales` TEXT NOT NULL,
    `registrado_por` BIGINT UNSIGNED NULL,
    `created_at` TIMESTAMP NULL,
    `updated_at` TIMESTAMP NULL,
    UNIQUE KEY `damnificados_dni_unique` (`dni`),
    CONSTRAINT `damnificados_zona_id_foreign` FOREIGN KEY (`zona_id`) REFERENCES `zonas` (`id`) ON UPDATE CASCADE ON DELETE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
```

- **Uso de `CHAR(8)` de longitud fija:** Al ser el DNI peruano exactamente de 8 dígitos numéricos (`RF02`), el tipo `CHAR(8)` ocupa exactamente 8 bytes en el índice B-Tree sin overhead de prefijo de longitud variable (`VARCHAR`), acelerando las búsquedas puntuales en $O(\log N)$.

### 1.2. Persistencia Idempotente mediante `upsert` (`INSERT ... ON DUPLICATE KEY UPDATE`)
El repositorio [EloquentDamnificadoRepository.php](../../app/Repositories/EloquentDamnificadoRepository.php) implementa el contrato [DamnificadoRepositoryInterface.php](../../app/Repositories/Contracts/DamnificadoRepositoryInterface.php) ejecutando una operación atómica `upsert`:

```php
$this->model->newQuery()->upsert(
    [[
        'dni' => (string) $datos['dni'],
        'nombres' => (string) $datos['nombres'],
        'apellidos' => (string) $datos['apellidos'],
        'zona_id' => (int) $datos['zona_id'],
        'danos_materiales' => (string) ($datos['danos_materiales'] ?? ''),
        'registrado_por' => isset($datos['registrado_por']) ? (int) $datos['registrado_por'] : null,
    ]],
    ['dni'],
    ['nombres', 'apellidos', 'zona_id', 'danos_materiales', 'updated_at']
);
```

En MySQL 8, Eloquent compila esta instrucción en una única sentencia nativa:
```sql
INSERT INTO `damnificados` (`dni`, `nombres`, `apellidos`, `zona_id`, `danos_materiales`, `registrado_por`, `created_at`, `updated_at`)
VALUES ('71234567', 'Carlos Alberto', 'Huamán Quispe', 1, 'Colapso parcial...', 1, NOW(), NOW())
ON DUPLICATE KEY UPDATE
    `nombres` = VALUES(`nombres`),
    `apellidos` = VALUES(`apellidos`),
    `zona_id` = VALUES(`zona_id`),
    `danos_materiales` = VALUES(`danos_materiales`),
    `updated_at` = VALUES(`updated_at`);
```

**Ventajas arquitectónicas:**
1. **Idempotencia ante reintentos de la cola (`$tries = 3`):** Si un worker procesa un job y sufre un corte de red justo después del commit, el reintento del job no fallará con excepción `SQLSTATE[23000]: Integrity constraint violation: 1062 Duplicate entry`, sino que actualizará idempotentemente el mismo registro.
2. **Cero duplicados tras expiración del TTL de Redis:** Si un mismo DNI vuelve a enviarse después de las 24 horas de TTL en Redis, MySQL consolida el registro existente sin duplicar filas.

### 1.3. Protección del Pool de Conexiones de MySQL mediante Workers Asíncronos (`ADR-003`)
Si 2,000 brigadistas ejecutaran `INSERT` síncronos contra MySQL desde las peticiones HTTP:
- Se agotarían las conexiones máximas del motor (`max_connections = 151` por defecto en MySQL 8).
- Aumentaría la contención de bloqueos de índice (*gap locks / row locks*) en `InnoDB`.

Al desacoplar la escritura mediante [RegistrarDamnificadoJob.php](../../app/Jobs/RegistrarDamnificadoJob.php) en la cola `empadronamiento`, el número de escrituras concurrentes contra MySQL queda estrictamente acotado al número de procesos *Worker* configurados ($M$ workers), transformando picos abruptos de 2,000 VUs en un flujo laminar constante que vacía el backlog en $< 10\text{ min}$ (`AC01`).

---

## 2. Estrategia de Deduplicación y Caché en Memoria (`Redis 7 + AOF`)

### 2.1. Primera Barrera Anti-Duplicados: Reserva Atómica $O(1)$ con `SETNX`
En [RedisDeduplicacionCache.php](../../app/Repositories/RedisDeduplicacionCache.php), cada solicitud de captura ejecuta:

```text
SETNX dni:71234567 "1"
EXPIRE dni:71234567 86400
```

- **Complejidad Temporal $O(1)$:** Redis procesa `SETNX` en un único hilo (*single-threaded event loop*) en memoria RAM en menos de $0.2\text{ ms}$, haciendo imposible que dos peticiones simultáneas con el mismo DNI obtengan `1` al mismo tiempo.
- **Descarte Temprano (*Fail-Fast*):** Cuando un segundo brigadista envía un DNI ya reservado, `SETNX` devuelve `0` y [EmpadronamientoController.php](../../app/Http/Controllers/EmpadronamientoController.php) responde `409 Conflict` inmediatamente, ahorrando serialización de jobs en la cola y operaciones de E/S en MySQL.

### 2.2. Durabilidad de Colas y Bloqueos con Persistencia `AOF` (`infra/redis/redis.conf`)
Para cumplir el escenario de disponibilidad `AC04` (*0 jobs perdidos ante reinicio*), [infra/redis/redis.conf](../../infra/redis/redis.conf) habilita:
- `appendonly yes` y `appendfsync everysec`: Registra cada operación de escritura (`SETNX`, `RPUSH` de la cola `empadronamiento`) en el log AOF con `fsync` cada segundo y preámbulo híbrido RDB (`aof-use-rdb-preamble yes`).
- `maxmemory-policy noeviction`: Impide que Redis desaloje llaves de la cola `queues:empadronamiento` o reservas `dni:*` bajo presión de memoria.

### 2.3. Caché de Reportes Estadísticos por Zona (`Cache-Aside` en `ReporteService`)
El servicio [ReporteService.php](../../app/Services/ReporteService.php) aplica el patrón **Cache-Aside** sobre la llave `reportes:metricas_por_zona` con un `TTL = 60 segundos`:

| Escenario de Consulta (`GET /api/reportes`) | Operación Ejecutada | Complejidad | Latencia Promedio Estimada | Impacto en MySQL 8 |
| :--- | :--- | :---: | :---: | :--- |
| **Sin Caché (Cache Miss / 1ra petición)** | `SELECT zonas.*, (SELECT COUNT(*) FROM damnificados WHERE zona_id = zonas.id) ...` | $O(Z \cdot \log D)$ | `18 ms – 65 ms` | 1 consulta agregada `WITH COUNT` por petición |
| **Con Caché Redis (Cache Hit durante 60 s)** | `GET empadronamiento_cache_reportes:metricas_por_zona` (Redis DB 1) | $O(1)$ | **`0.4 ms – 1.8 ms`** | **0 consultas a MySQL** (reducción del 97% en latencia) |

---

## 3. Evidencias Verificadas de Calidad y Ejecución Continua (CI/CD)

Todas las validaciones críticas de calidad, contrato API, flujo de navegador y esquema SQL se ejecutan de forma automatizada en cada *push* sobre `main` mediante [`.github/workflows/ci.yml`](../../.github/workflows/ci.yml) (entorno Ubuntu con PHP 8.3, MySQL 8.0 y Redis 7 Alpine).

### 3.1. Pruebas Unitarias, Integración y Cobertura (`PHPUnit 11` + `PCOV`)
- **Comando en CI:** `vendor/bin/phpunit --colors=always --testdox --coverage-text --coverage-clover=storage/logs/clover.xml`
- **Resultado verificado:** **18/18 pruebas aprobadas (53 aserciones, 0 fallos)**.
- **Cobertura de lógica núcleo:** **100%** en `EmpadronamientoService`, `PadronService`, `RegistrarDamnificadoJob`, `LoginRequest` y `StoreDamnificadoRequest`; **96.30%** en `ReporteService`.
- **Suites cubiertas:**
  - `Tests\Unit\EmpadronamientoServiceTest` (3 tests: reserva atómica `SETNX`, rechazo de duplicado, validación de DNI).
  - `Tests\Unit\RegistrarDamnificadoJobTest` (2 tests: `upsertPadron` idempotente y registro en `failed()`).
  - `Tests\Feature\AuthTest` (3 tests: token Sanctum `200`, credenciales inválidas `422`, validación `422`).
  - `Tests\Feature\CapturaTest` (4 tests: sin token `401`, captura válida `202`, DNI duplicado `409`, payload inválido `422`).
  - `Tests\Feature\PadronTest` (3 tests: sin token `401`, rol brigadista bloqueado `403`, coordinador consulta y filtra por zona `200`).
  - `Tests\Feature\ReporteTest` (3 tests: sin token `401`, rol brigadista bloqueado `403`, métricas y caché `200`).
- **Artefacto publicado:** `storage/logs/clover.xml` dentro de `ci-quality-artifacts`.

### 3.2. Contrato Interactivo OpenAPI 3.0 (`L5-Swagger`)
- **Comando en CI:** `php artisan l5-swagger:generate`
- **Artefacto publicado:** `storage/api-docs/api-docs.json` dentro de `ci-quality-artifacts` (disponible en `/api/documentation`).
- **Endpoints documentados con esquema `Bearer Sanctum`:**
  - `POST /api/auth/token` (`200`, `400`, `401`, `422`)
  - `POST /api/captura` (`202 Accepted`, `400`, `401`, `409 Conflict`, `422`)
  - `GET /api/padron` (`200`, `401`, `403`)
  - `GET /api/reportes` (`200`, `401`, `403`)

### 3.3. Pruebas End-to-End en Navegador Real (`Playwright` + Chromium)
- **Especificación:** [`tests/e2e/empadronamiento.spec.js`](../../tests/e2e/empadronamiento.spec.js) ejecutada contra servidor Laravel + `queue:work` + MySQL 8 + Redis 7 reales.
- **Resultado verificado:** **5/5 escenarios aprobados (`Failed: 0`, `Flaky: 0`, duración total: `10.1 s`)**:
  1. Redirección de rutas protegidas hacia `/login` sin sesión activa.
  2. Rechazo de credenciales inválidas en el formulario de acceso.
  3. Flujo completo de **Brigadista**: inicio de sesión, captura de damnificado y bloqueo RBAC (`403`) en módulos de Coordinador.
  4. Flujo completo de **Coordinador**: visualización del damnificado en el Padrón Consolidado y carga de Reportes Estadísticos.
  5. Accesibilidad del manifiesto PWA (`manifest.webmanifest`) y revocación de sesión al cerrar sesión.
- **Artefacto publicado:** reporte HTML interactivo con capturas automáticas (`playwright-e2e-report`).

### 3.4. Validación de Script SQL e Índices en MySQL 8
- **Verificación en CI:** importación limpia de [`database/sql/padron_db.sql`](../../database/sql/padron_db.sql) sobre una base de datos vacía (`padron_db_sql_check`).
- **Resultado verificado:** creación exitosa de las 4 tablas (`users`, `zonas`, `damnificados`, `personal_access_tokens`) y confirmación mediante `SHOW INDEX FROM damnificados` de los índices `BTREE`: `PRIMARY`, `damnificados_dni_unique`, `idx_damnificados_zona_updated`, `idx_damnificados_updated_at` e `idx_damnificados_geo`.

### 3.5. Suites Complementarias de Integración y Estrés (Local / Staging)
Adicionalmente al pipeline CI, el repositorio versiona herramientas reproducibles para pruebas manuales y de carga:
- **Colección Postman:** `tests/postman/empadronamiento-sprint2.postman_collection.json` (flujo completo con `pm.test()` para `200`, `202`, `409` y `422`).
- **Prueba de carga `k6`:** `k6/load-test-empadronamiento.js` con rampa progresiva de `100` a `2,000 VUs` concurrentes y umbrales definidos según `AC01`/`AC03` (`http_req_duration p(95) < 2000 ms`, `http_req_failed < 1%`).
---

## 4. Estrategia de Escalabilidad de Base de Datos y Versionamiento SQL

Para sostener crecimiento sostenido de registros y picos concurrentes de lectura/escritura durante una emergencia, la capa de datos aplica cuatro mecanismos complementarios:

### 4.1. Indexación Compuesta y Eliminación de *Filesort*
La migración [`2026_12_12_000001_add_scalability_indexes_to_damnificados_table.php`](../../database/migrations/2026_12_12_000001_add_scalability_indexes_to_damnificados_table.php) complementa `UNIQUE(dni)` con tres índices orientados a las consultas críticas del sistema:

| Índice | Columnas | Consulta Optimizada | Impacto en Escalabilidad |
| :--- | :--- | :--- | :--- |
| `damnificados_dni_unique` | `(`dni`)` | Deduplicación y `UPSERT` idempotente | Búsqueda B-Tree fija de 8 bytes en $O(\log N)$ |
| `idx_damnificados_zona_updated` | `(`zona_id`, `updated_at`)` | `GET /dashboard?zona_id=X` ordenado por `updated_at DESC` | Evita *full table scan* y `Using filesort` en MySQL 8 |
| `idx_damnificados_updated_at` | `(`updated_at`)` | Listado consolidado paginado sin filtro de zona | Paginación estable en tiempo constante sobre páginas recientes |
| `idx_damnificados_geo` | `(`latitud`, `longitud`)` | Consultas de rango geográfico GPS en mapas | Acelera filtros por cuadrante de emergencia |

### 4.2. Separación de Lecturas y Escrituras (*Read/Write Splitting*)
En [`config/database.php`](../../config/database.php) la conexión `mysql` está preparada para enrutar escrituras (`INSERT`/`UPSERT` de los workers) hacia el nodo primario (`DB_WRITE_HOST`) y derivar lecturas intensivas (`PadronService`, `ReporteService`) hacia réplicas de lectura (`DB_READ_HOST`):

- **`sticky => true`:** Garantiza consistencia *read-your-own-writes* dentro del mismo ciclo HTTP cuando un usuario escribe y consulta inmediatamente.
- **Fallback transparente:** Si `DB_READ_HOST` o `DB_WRITE_HOST` no se definen, ambos apuntan automáticamente a `DB_HOST`, manteniendo compatibilidad total en desarrollo y CI.

### 4.3. Desacople Horizontal y Escalabilidad Futura
1. **Amortiguación de escrituras (`Redis 7 + Queue Workers`):** Convierte ráfagas de hasta 2,000 brigadistas en escrituras controladas al ritmo de $M$ workers, evitando la saturación de `max_connections` en MySQL.
2. **Descarga de agregaciones (`Cache-Aside` en Redis DB 1):** `ReporteService` sirve métricas por zona con `TTL = 60 s`, reduciendo los `COUNT(*) GROUP BY` sobre MySQL en más de un 95% durante picos de consulta del Coordinador.
3. **Ruta de escalamiento a millones de registros:** El esquema está listo para particionamiento horizontal (*MySQL Partitioning* por `zona_id` o archivado histórico por evento de emergencia) sin modificar los contratos de `app/Repositories/Contracts/`.

### 4.4. Versionamiento de la Base de Datos en GitHub
El repositorio incluye ambos mecanismos reproducibles de reconstrucción y auditoría:
- **Migraciones incrementales y seeders:** [`database/migrations/`](../../database/migrations) y [`database/seeders/DatabaseSeeder.php`](../../database/seeders/DatabaseSeeder.php).
- **Script SQL consolidado:** [`database/sql/padron_db.sql`](../../database/sql/padron_db.sql) (validado automáticamente contra una instancia limpia de MySQL 8 en cada ejecución de [`.github/workflows/ci.yml`](../../.github/workflows/ci.yml)).
