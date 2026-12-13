-- ============================================================================
-- Sistema de Empadronamiento en Zonas de Emergencia (Defensa Civil - Ayacucho)
-- Script SQL completo de esquema relacional, índices de escalabilidad y datos
-- Motor objetivo: MySQL 8.0+ (InnoDB / utf8mb4_unicode_ci)
--
-- Uso rápido:
--   CREATE DATABASE IF NOT EXISTS padron_db CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
--   USE padron_db;
--   SOURCE database/sql/padron_db.sql;
--
-- Nota de seguridad: Los usuarios de prueba con contraseñas cifradas (bcrypt)
-- se siembran mediante `php artisan db:seed` (database/seeders/DatabaseSeeder.php).
-- ============================================================================

SET NAMES utf8mb4;
SET TIME_ZONE = '+00:00';
SET FOREIGN_KEY_CHECKS = 0;

DROP TABLE IF EXISTS `damnificados`;
DROP TABLE IF EXISTS `personal_access_tokens`;
DROP TABLE IF EXISTS `zonas`;
DROP TABLE IF EXISTS `users`;

-- ----------------------------------------------------------------------------
-- Tabla: users (Brigadistas y Coordinadores de Defensa Civil)
-- ----------------------------------------------------------------------------
CREATE TABLE `users` (
    `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    `name` VARCHAR(120) NOT NULL,
    `email` VARCHAR(150) NOT NULL,
    `email_verified_at` TIMESTAMP NULL DEFAULT NULL,
    `password` VARCHAR(255) NOT NULL,
    `role` VARCHAR(30) NOT NULL DEFAULT 'brigadista',
    `remember_token` VARCHAR(100) NULL DEFAULT NULL,
    `created_at` TIMESTAMP NULL DEFAULT NULL,
    `updated_at` TIMESTAMP NULL DEFAULT NULL,
    PRIMARY KEY (`id`),
    UNIQUE KEY `users_email_unique` (`email`),
    KEY `users_role_index` (`role`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Tabla: zonas (Sectores y distritos afectados por la emergencia)
-- ----------------------------------------------------------------------------
CREATE TABLE `zonas` (
    `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    `nombre` VARCHAR(150) NOT NULL,
    `nivel_afectacion` ENUM('bajo', 'medio', 'alto', 'critico') NOT NULL DEFAULT 'alto',
    `poblacion_estimada` INT UNSIGNED NOT NULL DEFAULT 0,
    `created_at` TIMESTAMP NULL DEFAULT NULL,
    `updated_at` TIMESTAMP NULL DEFAULT NULL,
    PRIMARY KEY (`id`),
    UNIQUE KEY `zonas_nombre_unique` (`nombre`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Tabla: damnificados (Padrón Único Consolidado con índices de escalabilidad)
-- ----------------------------------------------------------------------------
CREATE TABLE `damnificados` (
    `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    `dni` CHAR(8) NOT NULL COMMENT 'Clave única física anti-duplicados (RF03, AC03)',
    `nombres` VARCHAR(120) NOT NULL,
    `apellidos` VARCHAR(120) NOT NULL,
    `zona_id` BIGINT UNSIGNED NOT NULL,
    `danos_materiales` TEXT NOT NULL,
    `latitud` DECIMAL(10, 7) NULL DEFAULT NULL,
    `longitud` DECIMAL(10, 7) NULL DEFAULT NULL,
    `precision_gps` INT UNSIGNED NULL DEFAULT NULL COMMENT 'Precisión del GPS en metros',
    `registrado_por` BIGINT UNSIGNED NULL DEFAULT NULL,
    `created_at` TIMESTAMP NULL DEFAULT NULL,
    `updated_at` TIMESTAMP NULL DEFAULT NULL,
    PRIMARY KEY (`id`),
    UNIQUE KEY `damnificados_dni_unique` (`dni`),
    KEY `idx_damnificados_zona_updated` (`zona_id`, `updated_at`),
    KEY `idx_damnificados_updated_at` (`updated_at`),
    KEY `idx_damnificados_geo` (`latitud`, `longitud`),
    KEY `damnificados_registrado_por_foreign` (`registrado_por`),
    CONSTRAINT `damnificados_zona_id_foreign`
        FOREIGN KEY (`zona_id`) REFERENCES `zonas` (`id`)
        ON UPDATE CASCADE ON DELETE RESTRICT,
    CONSTRAINT `damnificados_registrado_por_foreign`
        FOREIGN KEY (`registrado_por`) REFERENCES `users` (`id`)
        ON DELETE SET NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Tabla: personal_access_tokens (Tokens Bearer de Laravel Sanctum)
-- ----------------------------------------------------------------------------
CREATE TABLE `personal_access_tokens` (
    `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    `tokenable_type` VARCHAR(255) NOT NULL,
    `tokenable_id` BIGINT UNSIGNED NOT NULL,
    `name` TEXT NOT NULL,
    `token` VARCHAR(64) NOT NULL,
    `abilities` TEXT NULL DEFAULT NULL,
    `last_used_at` TIMESTAMP NULL DEFAULT NULL,
    `expires_at` TIMESTAMP NULL DEFAULT NULL,
    `created_at` TIMESTAMP NULL DEFAULT NULL,
    `updated_at` TIMESTAMP NULL DEFAULT NULL,
    PRIMARY KEY (`id`),
    UNIQUE KEY `personal_access_tokens_token_unique` (`token`),
    KEY `personal_access_tokens_tokenable_type_tokenable_id_index` (`tokenable_type`, `tokenable_id`),
    KEY `personal_access_tokens_expires_at_index` (`expires_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- Datos iniciales del catálogo de zonas de emergencia (Ayacucho)
-- ----------------------------------------------------------------------------
INSERT INTO `zonas` (`id`, `nombre`, `nivel_afectacion`, `poblacion_estimada`, `created_at`, `updated_at`) VALUES
    (1, 'Sector Huamanga Centro', 'critico', 1500, NOW(), NOW()),
    (2, 'Distrito San Juan Bautista', 'alto', 1200, NOW(), NOW()),
    (3, 'Distrito Carmen Alto', 'alto', 950, NOW(), NOW()),
    (4, 'Distrito Jesús Nazareno', 'medio', 800, NOW(), NOW()),
    (5, 'Sector Mollepata', 'bajo', 450, NOW(), NOW());

SET FOREIGN_KEY_CHECKS = 1;