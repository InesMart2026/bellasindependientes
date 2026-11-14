# Spec — Nacional + Planes por link + Trial 12h + Home VIP

**Fecha:** 2026-11-14 · **Estado:** aprobado por el usuario
**Alcance:** expansión nacional, nuevos planes de pago por link Mercado Pago, trial gratis de 12 horas, secciones TOP VIP/RECOMMENDADOS en el home.

---

## 1. Decisiones de negocio (validadas con el usuario)

| # | Decisión |
|---|---|
| D1 | El sitio pasa de 1 provincia (Tucumán) a **toda la Argentina**. Copy/SEO nacional puro: se elimina "Tucumán" de titles, metas, og:, textos visibles y JSON-LD (país Argentina, sin dirección local). |
| D2 | Planes nuevos y **únicos** (se desactivan horas, 1 día $15.000 e invitaciones): 1 semana $10.000 · 2 semanas $20.000 · 1 mes $30.000. |
| D3 | Cada plan tiene **link de pago Mercado Pago** (mpago.la), sin checkout automático: 7d→`https://mpago.la/1wgFaKM`, 14d→`https://mpago.la/2rZmDxW`, 30d→`https://mpago.la/2B462G7`. |
| D4 | Activación **por aprobación manual**: la usuaria paga el link, sube comprobante/número MP → estado pendiente → la dueña aprueba desde panel `dashboard/pagos.html` → `activate_slot`. |
| D5 | **Trial gratis = 12 horas desde la subida de la primera foto** y solo con perfil verificado. Pasadas 12h: **se borra la foto físicamente y el perfil deja de verse** hasta que pague. |
| D6 | El link "Planes" **desaparece del header**. Los planes se muestran solo en `dashboard/plan.html` (tras KYC aprobado) y como **upsell** en el flujo de subida de fotos ("querés más fotos / estar en TOP → elegí plan"). |
| D7 | Home con dos secciones: **TOP VIP** (solo quienes compraron el plan de 1 mes, `destacada=true`) y **RECOMMENDADOS** (cualquier perfil pago verificado). Si una sección queda vacía, no se muestra. Los trial **nunca** aparecen en el home (sí en las páginas de categoría). |
| D8 | El sistema de **invitaciones (7 días gratis) se elimina**: `invitacion.html` → redirect, paquetes de invitación desactivados, RPC `canjear_invitacion` sin EXECUTE para anon/authenticated. |
| D9 | Se entrega **por fases** (Enfoque A): cada fase se verifica y deploya por separado. |

---

## 2. Fases

### Fase 1 — Front puro (sin cambios de DB, riesgo cero)

1. **Header**: quitar `<a href="/planes.html">Planes</a>` de todas las páginas públicas que lo tengan (verificar `index`, `mujeres`, `hombres`, `trans`, `masajistas` y buscar el patrón en todo el repo).
2. **Redirecciones** en `_redirects` (raíz):
   - `/planes / 301`
   - `/invitacion / 301`
   - Sin loop: `/` no tiene regla propia; la cadena `/planes.html` → (307 nativo) `/planes` → (301) `/` termina en 200.
3. **Sitemap**: baja `planes.html` (las 15 URLs restantes ya están sin extensión).
4. **SEO nacional** — reemplazar "Tucumán" → "Argentina" (o frase natural nacional) en:
   - `<title>`, `meta description`, `og:title`, `og:description` de todas las páginas públicas (incluye `perfil.html`, `denunciar.html`, legales si lo mencionan).
   - JSON-LD de `index.html`: quitar `addressLocality`/`containedInPlace` Tucumán; país Argentina.
   - Textos visibles del home ("verificadas en Tucumán" → nacional).
   - Verificar con grep que no quede "tucumán|tucuman" en HTML público (los slugs de `provincias_catalogo` y comentarios de código quedan igual — siguen siendo válidos).
5. **Invitaciones (D8)**: quitar links/entradas a `invitacion.html` en el front (grep `invitacion.html`).

**Criterio de aceptación F1:** curl → `/planes` e `/invitacion` responden 301 a `/`; grep sin "tucumán" en HTML público; header sin "Planes"; sitemap sin `planes.html`.

### Fase 2 — Planes nuevos + pago por link

**Migración `024_planes_nuevos.sql`:**

```sql
-- 1. Columna de link de pago
ALTER TABLE packages ADD COLUMN IF NOT EXISTS link_pago TEXT;

-- 2. Los 3 planes nuevos
INSERT INTO packages (nombre, dias, horas, precio_total, precio_dia, destacada, activo, orden, link_pago) VALUES
  ('1 semana',  7,  0, 10000, 1428.57, false, true, 10, 'https://mpago.la/1wgFaKM'),
  ('2 semanas', 14, 0, 20000, 1428.57, false, true, 20, 'https://mpago.la/2rZmDxW'),
  ('1 mes',     30, 0, 30000, 1000,    true,  true, 30, 'https://mpago.la/2B462G7')
ON CONFLICT DO NOTHING;

-- 3. Desactivar horas + 1 día + invitaciones (patrón 020: sin DELETE)
UPDATE packages SET activo = false
 WHERE activo = true
   AND id NOT IN (SELECT id FROM packages WHERE link_pago IS NOT NULL);
```

- `destacada=true` **solo** en 1 mes → `activate_slot` (001) ya copia `destacada` del paquete al perfil. Es lo que separa TOP VIP de RECOMENDADOS.
- **No se borra nada**: histórico de pagos (FK) intacto; rollback = UPDATE de `activo`.

**Front de planes (`dashboard/plan.html`):**
- Lista solo `packages activos` (ya lo hace) — ahora muestra los 3 nuevos.
- Botón "Comprar" → abre `link_pago` en pestaña nueva.
- Debajo: formulario **"Ya pagué"**: número/comprobante de pago (texto) + botón → RPC `registrar_pago_link(package_id, comprobante)` (SECURITY DEFINER — `pagos` no tiene política de INSERT; la RPC valida el paquete y toma `monto`/`dias` de la fila del paquete, nunca del cliente) → inserta `pagos` con `status='pending'` y `mp_payment_id = comprobante` → mensaje "Tu pago está en revisión".
- **Puerta**: si `estado_verificacion` no está aprobado → pantalla "Verificate para publicar" con link a `/dashboard/verificacion.html` (los planes no se listan).

**Panel admin (`dashboard/pagos.html`) — nuevo, solo para la dueña:**
- Lista `pagos` con `status='pending'`: fecha, paquete, monto, `mp_payment_id` (comprobante).
- Botón **Aprobar** → edge function `admin-pagos` (service role, patrón `admin-kyc`) → RPC `aprobar_pago(pago_id)` SECURITY DEFINER → `status='approved'` + `PERFORM activate_slot(pago_id, 'link_mp')`.
- Botón **Rechazar** → `status='rejected'` (ella puede repetir el flujo). El CHECK existente de `pagos.status` ya admite `pending/approved/rejected` — no cambia el esquema.
- Mismo guard que el resto del admin (la dueña ya tiene pantallas admin en `dashboard/`: denuncias, revisión).

**Criterio de aceptación F2:** plan.html con KYC pendiente muestra la puerta; con KYC aprobado lista 3 planes y el link abre mpago.la; comprobante pendiente → aparece en `dashboard/pagos.html` → aprobar → perfil visible y `destacada=true` si era el mes.

### Fase 3 — Trial 12 horas

**Migración `025_trial_12h.sql`:**
- `ALTER TABLE escorts ADD COLUMN IF NOT EXISTS trial_empezo_at TIMESTAMPTZ;`
  - `NULL` = no es trial (nunca fue trial, o ya pagó).
  - No NULL + sin pago vigente = trial activo.
- RPC `activar_trial_12h()` SECURITY DEFINER (EXECUTE anon, authenticated):
  - Exige: `estado_verificacion` aprobado, perfil propio, **0 fotos** previas (es la primera), **sin pago vigente** (`activa=true AND visible_hasta>=now()` → no-op), `trial_empezo_at IS NULL` (solo una vez por perfil).
  - Efecto: `activa=true`, `visible_hasta=now()+'12 hours'`, `trial_empezo_at=now()`.
- `activate_slot` (001, `CREATE OR REPLACE`): al aprobar un pago real, además de lo actual → `trial_empezo_at = NULL` (deja de ser trial; `GREATEST` ya garantiza continuidad de visibilidad).

**Front (`dashboard/fotos.html` + `js/upload.js`):**
- **Aviso obligatorio** (modal con checkbox de aceptación) antes de la primera subida sin plan:
  > "Tu foto se publicará durante 12 horas. Pasado ese tiempo se eliminará y tu perfil dejará de verse hasta que contrates un plan."
- Subida de la 1ª foto verificada sin plan → llamar `activar_trial_12h()`.
- **Límite**: sin plan activo, máximo **1 foto**. Intentar subir la 2da → bloqueo + upsell:
  > "Subí más fotos y aparecé en TOP VIP — elegí un plan" → `dashboard/plan.html`.
- **Tras vencer el trial** (detectable en el dashboard porque `visible_hasta < now()` y `trial_empezo_at` no NULL): banner "Tu perfil dejó de verse — activá un plan".

**Cron `cron-expirar-trial` (edge function, schedule cada 10 min — configurar junto a donde está programado `cron-resumen-kyc`):**
- Para cada perfil con `trial_empezo_at IS NOT NULL` y `visible_hasta < now()`:
  - Borrar **físicamente** los objetos del bucket `escort-photos` (service role) y sus filas de la tabla `photos`.
  - `activa=false` (la RLS ya lo oculta; esto limpia el estado).
- Idempotente: correr dos veces no rompe.

**Visibilidad:** la RLS pública actual (`activa AND visible_hasta>=now()`) **no cambia**. La distinción trial/pago vive en `trial_empezo_at` y se filtra por query según la página (home excluye; categorías incluyen).

**Criterio de aceptación F3:** perfil verificado sin plan sube 1 foto → visible 12h; 2da foto bloqueada con upsell; con reloj acelerado (set `visible_hasta` manual a pasado) el cron borra la foto del storage y el perfil no se ve; pago aprobado durante trial → perfil sigue visible y `trial_empezo_at` queda NULL.

### Fase 4 — Home

- **`js/gallery.js`**: `fetchEscorts` gana un modo `scope`:
  - `home`: excluye trial (`trial_empezo_at IS NULL`); TOP VIP = `destacada=true`; RECOMMENDADOS = resto de pagos, orden `visible_hasta DESC`.
  - `categoria` (default): comportamiento actual, incluye trial vigente.
- **`index.html`**: dos secciones nuevas — "TOP VIP" y "RECOMMENDADOS" — render vacío ⇒ sección oculta (`display:none`).
- Las grillas de categorías del home pasan al modo `home` (sin trial). Las páginas `/mujeres` etc. quedan en modo `categoria`.

**Criterio de aceptación F4:** con 0 pagos, home sin secciones nuevas; con pago de 1 mes → aparece TOP VIP + RECOMMENDADOS con ese perfil; con trial activo → visible en `/mujeres`, invisible en home.

---

## 3. Manejo de errores

| Caso | Comportamiento |
|---|---|
| Comprobante rechazado | `pagos.status='rejected'`; la usuaria puede subir otro desde plan.html; nada se activa. |
| "Pago" sin pagar | Solo la dueña aprueba desde el panel; no hay activación automática. |
| Pago durante el trial | `activate_slot` usa `GREATEST(visible_hasta, now())` → sin hueco; limpia `trial_empezo_at`. |
| Cron caído | La visibilidad vence igual (RLS por `visible_hasta`); la foto no-visible queda hasta el próximo run. Se monitorea con el mismo canal que `cron-resumen-kyc`. |
| RPC trial llamada 2 veces | Guard con `trial_empezo_at IS NULL` + condición de 0 fotos → idempotente. |
| URL vieja `/planes` o `/invitacion` | 301 a `/`. |

## 4. Verificación

- **F1:** curls de 301, grep "tucumán" = 0 en HTML público, header sin Planes, sitemap correcto.
- **F2:** flujo completo manual (subir comprobante → panel → aprobar → perfil visible); gate con KYC pendiente.
- **F3:** reloj acelerado (`UPDATE escorts SET visible_hasta = now() - interval '1 minute'`) → correr cron → foto borrada del storage (verificar 404 del objeto).
- **F4:** home con 0, 1 y 2 pagos; trial en home vs categoría.
- Regresión: smoke test del sitio por fase (home, categorías, perfil, dashboard login) antes de pasar a la siguiente.

## 5. Fuera de alcance (explícito)

- SEO por provincia (`/tucuman`, …) — posible fase 2 futura.
- Checkout automático MP (se conserva el código de `crear-pago`/`webhook` sin usarlo en este flujo; no se borra).
- Cambios a RLS, KYC, `robots.txt`, páginas de dashboard/perfil (noindex intacto).
- Límite de fotos para perfiles pagos: se mantiene el comportamiento actual (sin cambio).
