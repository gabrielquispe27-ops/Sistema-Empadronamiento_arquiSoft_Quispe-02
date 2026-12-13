import { test, expect } from '@playwright/test';

const BRIGADISTA = {
  email: 'brigadista@defensacivil.gob.pe',
  password: 'Brigadista2026!',
};

const COORDINADOR = {
  email: 'coordinador@defensacivil.gob.pe',
  password: 'Coordinador2026!',
};

// DNI único de 8 dígitos por ejecución para evitar colisiones de deduplicación
const DNI_PRUEBA = String(70000000 + (Date.now() % 9999999)).slice(0, 8);
const NOMBRES_PRUEBA = 'Carlos Alberto';
const APELLIDOS_PRUEBA = 'Quispe E2E';

async function iniciarSesion(page, credenciales) {
  await page.goto('/login');
  await expect(page.locator('#formLogin')).toBeVisible();
  await page.fill('#email', credenciales.email);
  await page.fill('#password', credenciales.password);
  await Promise.all([
    page.waitForURL((url) => !url.pathname.endsWith('/login'), { timeout: 15000 }),
    page.click('#btnLogin'),
  ]);
}

test.describe.serial('Flujo E2E - Sistema de Empadronamiento Defensa Civil', () => {
  test('1. Rutas protegidas redirigen a /login sin sesión activa', async ({ page }) => {
    for (const ruta of ['/captura', '/dashboard', '/reportes']) {
      await page.goto(ruta);
      await expect(page).toHaveURL(/\/login/);
    }
  });

  test('2. Login rechaza credenciales inválidas', async ({ page }) => {
    await page.goto('/login');
    await page.fill('#email', BRIGADISTA.email);
    await page.fill('#password', 'ClaveIncorrecta123!');
    await page.click('#btnLogin');
    await expect(page).toHaveURL(/\/login/);
  });

  test('3. Brigadista inicia sesión, registra un damnificado y no accede a módulos de Coordinador', async ({ page }) => {
    // Evitar llamadas externas a RENIEC durante pruebas automatizadas
    await page.route('**/captura/consultar-dni/**', (route) =>
      route.fulfill({
        status: 404,
        contentType: 'application/json',
        body: JSON.stringify({ encontrado: false }),
      })
    );

    await iniciarSesion(page, BRIGADISTA);
    await page.goto('/captura');
    await expect(page.locator('#formCaptura')).toBeVisible();

    await page.fill('#dni', DNI_PRUEBA);
    await page.fill('#nombres', NOMBRES_PRUEBA);
    await page.fill('#apellidos', APELLIDOS_PRUEBA);

    // Seleccionar la primera zona disponible del catálogo
    const primeraZona = await page.locator('#zona_id option').evaluateAll((opts) => {
      const valida = opts.find((o) => o.value && o.value.trim() !== '');
      return valida ? valida.value : '';
    });
    expect(primeraZona).not.toBe('');
    await page.selectOption('#zona_id', primeraZona);

    // Usar un chip de daño frecuente y completar descripción
    await page.locator('.dc-damage-chip').first().click();
    await page.fill('#danos_materiales', 'Techo de calamina desprendido - prueba E2E automatizada');

    const [respuestaCaptura] = await Promise.all([
      page.waitForResponse((res) => res.url().includes('/captura') && res.request().method() === 'POST'),
      page.click('#btnEnviar'),
    ]);
    expect(respuestaCaptura.status()).toBeLessThan(400);

    // Verificar control de acceso basado en roles (RBAC)
    const respDashboard = await page.goto('/dashboard');
    expect(respDashboard?.status() === 403 || !page.url().includes('/dashboard')).toBeTruthy();

    const respReportes = await page.goto('/reportes');
    expect(respReportes?.status() === 403 || !page.url().includes('/reportes')).toBeTruthy();
  });

  test('4. Coordinador visualiza el damnificado registrado en el Padrón y carga Reportes', async ({ page }) => {
    await iniciarSesion(page, COORDINADOR);

    // Verificar Padrón Consolidado (/dashboard) con reintento breve por si usa cola asíncrona
    await expect(async () => {
      await page.goto('/dashboard');
      await expect(page.locator('h1.page-title')).toContainText('Padrón Consolidado');
      await expect(page.locator('#tablaPadron')).toBeVisible();
      await expect(page.locator('#tablaPadron')).toContainText(DNI_PRUEBA);
    }).toPass({ timeout: 15000, intervals: [1500, 2500, 3500] });

    // Verificar Reportes Estadísticos (/reportes)
    await page.goto('/reportes');
    await expect(page.locator('h1.page-title')).toContainText('Reportes de Avance');
    await expect(page.locator('#chartCobertura')).toBeVisible();
    await expect(page.locator('#tablaReporteZonas tbody tr').first()).toBeVisible();
  });

  test('5. Manifiesto PWA accesible y cierre de sesión revoca el acceso', async ({ page, request }) => {
    await iniciarSesion(page, COORDINADOR);
    await page.goto('/dashboard');

    // Validar manifest de la PWA
    const manifestHref = await page.locator('link[rel="manifest"]').getAttribute('href');
    expect(manifestHref).toBeTruthy();
    const manifestResp = await request.get(manifestHref);
    expect(manifestResp.status()).toBe(200);
    const manifestJson = await manifestResp.json();
    expect(manifestJson.name || manifestJson.short_name).toBeTruthy();

    // Cerrar sesión desde la barra de navegación
    await Promise.all([
      page.waitForURL(/\/login/, { timeout: 15000 }),
      page.locator('#menuPrincipal form[action*="logout"] button[type="submit"]').click(),
    ]);

    // Confirmar que ya no puede volver a entrar sin autenticarse
    await page.goto('/dashboard');
    await expect(page).toHaveURL(/\/login/);
  });
});