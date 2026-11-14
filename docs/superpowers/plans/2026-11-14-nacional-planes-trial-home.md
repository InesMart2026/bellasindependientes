# Plan de implementación — Nacional + Planes por link + Trial 12h + Home VIP

**Fecha:** 2026-11-14
**Spec:** `docs/superpowers/specs/2026-11-14-nacional-planes-trial-home-design.md` (aprobado, commit `dfc898b`)
**Esfuerzo estimado:** 15 tareas en 4 fases; cada fase se verifica y deploya por separado (Enfoque A).

---

## Restricciones globales

- Commits convencionales atómicos; nunca `git add .`; nunca force-push a main.
- Push a `fix/redirect-indexacion` deploya producción automáticamente (tarda ~70s; timeout de shell ≥300000).
- No tocar: RLS existente, KYC, `robots.txt`, noindex de dashboard/perfil.
- UI en español rioplatense (es-AR).
- **Sin token/CLI de Supabase ni Cloudflare**: las migraciones SQL se aplican en el SQL editor, el deploy de edge functions y los schedules los hacés vos — todos los pasos así están marcados **HANDOFF**.
- WAF rate-limita curls seguidos: pausas de 3–20s entre requests de verificación en vivo.
- Ponytail: cambio mínimo, sin abstracciones ni features nuevas.

## Notas técnicas verificadas que condicionan el diseño

1. **Guard de columnas (013):** `guard_protected_columns` congela `activa`, `visible_hasta`, `destacada`, etc. para todo lo que no sea `service_role` o `app.bypass_guard='on'`. La RPC del trial debe prender ese flag con `set_config(..., true)` antes de su UPDATE — patrón de `accept_terms` (013, líneas 90–98).
2. **`pagos` sí tiene política INSERT** (001, `FOR INSERT WITH CHECK` con `status='pending'` y escort propia) — el spec decía que no. La RPC `registrar_pago_link` se mantiene igualmente porque **`dias` y `monto` deben salir de `packages` server-side**: con insert directo del navegador, la clienta podría insertar `dias=9999` y `activate_slot` la respetaría.
3. **No hace falta RPC `aprobar_pago`:** `activate_slot(pago_id, mp_payment)` (001) ya pone `status='approved'`, extiende `visible_hasta`, copia `destacada` del paquete y es idempotente. La edge function de aprobación la llama directo con `service_role` (misma conducta que la spec, una RPC privilegiada menos). *Desviación mínima de la spec, misma conducta observable.*
4. **`get_my_profile` no se toca:** su última definición es la 015 (30 columnas). `plan.html` y `fotos.html` leen `trial_empezo_at` con un SELECT directo a `escorts` — patrón ya usado en `plan.html:57-61`.
5. **`trial_empezo_at` debe congelarse en el guard** (agregar una línea al trigger de 013 dentro de la 025): si no, el navegador podría limpiar la columna y repetir el trial infinitamente (la cron borra las fotos y vuelve a haber 0 fotos).
6. `_redirects` **no existe** hoy (se borró en el revert `eea78b0`); se crea de cero solo con las 2 reglas nuevas. `/` no tiene regla → sin loop.

---

## FASE 1 — Front puro (sin DB, riesgo cero)

### Tarea 1 — Quitar "Planes" del header y de la tarjeta vacía

**Archivos:**
- Modificar (borrar la línea `<a href="/planes.html">Planes</a>` en el `<nav>`): `index.html`, `mujeres.html`, `hombres.html`, `trans.html`, `masajistas.html`, `perfil.html`, `denunciar.html`, `dashboard/pago-exitoso.html`, `legal/aviso-legal.html`, `legal/condiciones.html`, `legal/contacto.html`, `legal/cookies.html`, `legal/denunciar-trata.html`, `legal/dmca.html`, `legal/privacidad.html`, `legal/proteccion-menores.html`, `legal/retiro-contenido.html`, `legal/2257.html` (18 archivos).
- Modificar `js/gallery.js:116`: `div.href = '/planes.html'` → `div.href = '/dashboard/verificacion.html'`.

**No se tocan:** `planes.html` e `invitacion.html` (quedan redirigidas en la Tarea 2, nunca se sirven).

**Verificar:** `grep -r "planes.html\">Planes"` en `*.html` → solo 2 hits (`planes.html`, `invitacion.html`); `grep "planes.html" js/` → 0.

**Commit:** `feat(front): quitar link Planes del header y llevar tarjeta vacia a verificacion`

### Tarea 2 — Redirects y sitemap

**Archivos:**
- Crear `_redirects` (raíz) con exactamente:
  ```
  /planes       /    301
  /invitacion   /    301
  ```
- Modificar `sitemap.xml`: eliminar el bloque `<url>` de `https://bellasindependientes.com/planes` (líneas 28–32).

**Verificar:** grep en `_redirects` y sitemap (0 hits de `planes`); tras push: `curl -sI https://bellasindependientes.com/planes` → `301` con `Location: /` (pausa antes del siguiente curl). **No crear ninguna regla con destino `.html`** (loop 301↔307 del incidente `eea78b0`).

**Commit:** `feat(seo): redirigir /planes e /invitacion al home y bajar planes del sitemap`

### Tarea 3 — SEO nacional (quitar "Tucumán")

**Archivos y reemplazos** (título, meta description, og:title, og:description de cada uno):
- `index.html`: además, JSON-LD `WebSite` → `"name": "Bellas Independientes — Escorts en Argentina"`, `about.name` → "Directorio de escorts y acompañantes en Argentina", y `areaServed` → `{"@type": "Country", "name": "Argentina"}` (borrar City "San Miguel de Tucumán" y `containedInPlace`). Texto visible línea 129: "verificadas en Tucumán" → "verificadas en todo el país".
- `mujeres.html`, `hombres.html`, `trans.html`, `masajistas.html`, `perfil.html`: reemplazar "en Tucumán" por frase nacional natural ("en Argentina" / "cerca tuyo").

**No se tocan:** comentarios de código (`// "tucuman" en vez de…`), placeholders de `dashboard/verificacion.html`, `planes.html`/`invitacion.html`.

**Verificar:** `grep -ri "tucumán\|tucuman" --include="*.html"` → solo comentarios, las 2 páginas redirigidas y el dashboard.

**Commit:** `feat(seo): copy nacional — quitar Tucumán de titles, metas, og y JSON-LD`

### Tarea 4 — Verificación Fase 1 + push

1. Smoke test local: `grep` de las 3 tareas.
2. Push (timeout ≥300000) → deploy automático.
3. En vivo (con pausas): `/planes` e `/invitacion` → 301 a `/`; `/` → 200 con canonical sin cambio; sitemap → 15 locs, 0 con "planes"; home sin "Planes" en el nav.
4. Pedir a la usuaria verificar en GSC que las URLs siguen respondiendo bien.

---

## FASE 2 — Planes nuevos + pago por link

### Tarea 5 — Migración `024_planes_pago_link.sql`

**Archivo nuevo:** `supabase/migrations/024_planes_pago_link.sql`

Contenido (orden):

1. `ALTER TABLE packages ADD COLUMN IF NOT EXISTS link_pago TEXT;`
2. Insertar los 3 planes:
   ```sql
   INSERT INTO packages (nombre, dias, horas, precio_total, precio_dia, destacada, activo, orden, link_pago) VALUES
     ('1 semana',  7,  0, 10000, 1428.57, false, true, 10, 'https://mpago.la/1wgFaKM'),
     ('2 semanas', 14, 0, 20000, 1428.57, false, true, 20, 'https://mpago.la/2rZmDxW'),
     ('1 mes',     30, 0, 30000, 1000,    true,  true, 30, 'https://mpago.la/2B462G7');
   ```
   (Sin DELETE: `destacada=true` solo en 1 mes — `activate_slot` lo copia al perfil y eso separa TOP VIP de RECOMMENDADOS.)
3. Desactivar todo lo demás (horas, 1 día, invitaciones):
   ```sql
   UPDATE packages SET activo = false WHERE activo = true AND link_pago IS NULL;
   ```
4. RPC `registrar_pago_link(p_package_id UUID, p_comprobante TEXT) RETURNS JSONB` — `SECURITY DEFINER`, `SET search_path = public`:
   - `auth.uid()` NULL → `{ok:false, error:'no autenticado'}`.
   - Escort propia inexistente → error.
   - `p_comprobante` vacío (trim) → error "falta el comprobante".
   - Paquete: `activo = true` y `link_pago IS NOT NULL`, si no → "plan no disponible".
   - Si ya existe `pagos` con `status='pending'` de esta escort → `{ok:false, error:'ya tenés un pago en revisión'}` (la dueña lo rechaza desde el panel para destrabar).
   - `INSERT INTO pagos (escort_id, package_id, monto, dias, mp_payment_id, status)` con `monto`/`dias` **leídos del paquete** y `mp_payment_id = trim(p_comprobante)`.
   - `RETURN jsonb_build_object('ok', true)`.
   - `REVOKE ALL … FROM PUBLIC; GRANT EXECUTE … TO authenticated;` (estilo 023:94-95).
5. Eliminar invitaciones a nivel función (D8):
   ```sql
   REVOKE ALL ON FUNCTION canjear_invitacion(TEXT) FROM PUBLIC, anon, authenticated;
   REVOKE ALL ON FUNCTION aplicar_credito_gratis() FROM PUBLIC, anon, authenticated;
   ```

**HANDOFF:** aplicar en el SQL editor de Supabase.
**Verificar (en SQL editor):** `SELECT nombre, dias, precio_total, destacada, activo FROM packages ORDER BY orden;` → solo los 3 nuevos en `activo=true`, solo "1 mes" con `destacada=true`. Probar `SELECT registrar_pago_link(...)` como authenticated con y sin comprobante.

**Commit:** `feat(db): planes 7/14/30 dias con link de pago y rpc de comprobante`

### Tarea 6 — Edge function `admin-pagos`

**Archivo nuevo:** `supabase/functions/admin-pagos/index.ts` — clonar el molde de `admin-kyc/index.ts` (CORS, `constantTimeEquals` sobre `X-Admin-Key`, secrets `ADMIN_API_KEY`/`SB_URL`/`SB_SERVICE_ROLE` que ya existen en el proyecto).

Acciones (`body.accion`):
- `'listar'`: `admin.from('pagos').select('*, escorts(nombre, slug), packages(nombre)').eq('status','pending').order('created_at')` → `{ok:true, pagos: data}`.
- `'resolver'`: requiere `pago_id` (string) y `aprobar` (bool).
  - **Aprobar:** leer el pago; si `status !== 'pending'` → 409 "ya no está pendiente". Llamar `admin.rpc('activate_slot', { pago_id, mp_payment: pago.mp_payment_id || 'link_mp' })` (el comprobante escrito por la clienta se conserva). → `{ok:true}`.
  - **Rechazar:** `admin.from('pagos').update({status:'rejected'}).eq('id', pago_id).eq('status','pending')` → si `count===0` → 409; si no `{ok:true}`.

**HANDOFF:** deploy de la función (igual que se hicieron las demás).

### Tarea 7 — Panel `dashboard/pagos.html`

**Archivo nuevo:** clonar la estructura de `dashboard/denuncias.html` (puerta de clave admin reutilizando `sessionStorage.be_admin_key`, `callFn` con header `X-Admin-Key`, `noindex`, mismo CSS inline mínimo).

- Listado de pendientes: fecha, nombre/slug del perfil (link a `/perfil.html?slug=`), paquete, monto, comprobante (`mp_payment_id`).
- Por cada uno: botón **Aprobar** (con `confirm`) y **Rechazar** → `callFn('/admin-pagos', {accion:'resolver', pago_id, aprobar})` → recargar.
- Mensajes con el patrón `showMsg`; vacío → "No hay pagos pendientes."

**Commit (T6+T7):** `feat(pagos): panel manual de aprobacion de pagos por link`

### Tarea 8 — `dashboard/plan.html`

**Modificar:**
1. **Gate KYC:** después de renderizar el gate (línea 85), `return` temprano — sin verificar no se listan planes ni estado (spec D6/puerta).
2. **Borrar** el bloque "Semana gratis por invitación" completo (líneas 87–118: `credito_dias_gratis`, `aplicar_credito_gratis`).
3. **Copy:** "por días o por horas" → "por semanas o meses".
4. **Render de paquetes** (líneas 176–189): quitar cálculo de ahorro (`base = 15000`) y rama `porHora`; dejar `precio_total` grande + `precio_dia` "/ día"; badge "Recomendado" en `destacada`; botón "Contratar" → `window.open(pkg.link_pago, '_blank', 'noopener')` (sin `crear-pago`).
5. **Formulario "Ya pagué"** debajo de la grilla: `<select>` con los planes activos + input comprobante (obligatorio) + botón → `rpc('registrar_pago_link', {p_package_id, p_comprobante})` → éxito: mensaje "Tu pago está en revisión. Te activamos el plan cuando lo verifiquemos." y limpiar; error: mostrar `error` de la RPC.
6. **Pago pendiente recordatorio:** al cargar, `SELECT` propio de `pagos` `status='pending'` (RLS select own ya existe) → si hay, nota en `#plan-status`: "Tenés un pago en revisión."
7. **Select del perfil** (línea 59): agregar `trial_empezo_at` (se usa en la Fase 3, Tarea 11).

**Verificar:** con cuenta sin KYC → solo el gate; con KYC → 3 planes, "Contratar" abre `mpago.la`, comprobante llega como `pending`.

**Commit:** `feat(planes): plan.html con links de pago, comprobante y gate de verificacion`

### Tarea 9 — Verificación Fase 2 + push

1. **HANDOFF usuario:** aplicar 024 en SQL editor; deploy `admin-pagos`.
2. Push → deploy.
3. Flujo completo manual: crear perfil → KYC (o usar uno aprobado) → plan.html lista 3 planes → pagar link → enviar comprobante → aparece en `dashboard/pagos.html` → Aprobar → perfil visible (`activa=true`, `visible_hasta` +7/14/30 días); con el plan de 1 mes → `destacada=true`.
4. Rechazar un comprobante → `status='rejected'`, nada se activa, se puede reenviar.
5. Regresión: home, categorías, login, denuncias (el panel admin viejo sigue funcionando con la misma clave).

---

## FASE 3 — Trial 12 horas

### Tarea 10 — Migración `025_trial_12h.sql`

**Archivo nuevo:** `supabase/migrations/025_trial_12h.sql`

1. `ALTER TABLE escorts ADD COLUMN IF NOT EXISTS trial_empezo_at TIMESTAMPTZ;` — comentario: `NULL` = no es trial; con valor = trial activo o ya usado.
2. **Guard:** `CREATE OR REPLACE FUNCTION guard_protected_columns()` — copiar el cuerpo de 013 y agregar `NEW.trial_empezo_at := OLD.trial_empezo_at;` (nota 5 de arriba).
3. **`activate_slot`:** `CREATE OR REPLACE` copiando el cuerpo de 001 (líneas 84–110) y agregando `trial_empezo_at = NULL` en el `UPDATE escorts SET …` — al aprobar un pago deja de ser trial (continuidad garantizada por el `GREATEST` existente).
4. **RPC `activar_trial_12h() RETURNS JSONB`** — `SECURITY DEFINER`, `SET search_path = public`:
   - `auth.uid()` → escort propia; si no existe → error.
   - `estado_verificacion <> 'verificado'` → error "verificá tu identidad primero".
   - Si `activa AND visible_hasta >= now()`:
     - `trial_empezo_at IS NOT NULL` → `RETURN {ok:true}` (trial vigente, re-subida tras borrar foto: no resetea el reloj).
     - si no → error "ya tenés un plan activo".
   - `trial_empezo_at IS NOT NULL` (y sin plan) → error "tu prueba de 12 horas ya se usó".
   - `(SELECT count(*) FROM photos WHERE escort_id = e.id) > 0` → error (cinturón server-side del límite de 1 foto).
   - `PERFORM set_config('app.bypass_guard', 'on', true);` (patrón 013) y luego:
     `UPDATE escorts SET activa = true, visible_hasta = now() + interval '12 hours', trial_empezo_at = now() WHERE id = e.id;`
   - `RETURN {ok:true, trial:true}`.
   - `REVOKE ALL … FROM PUBLIC; GRANT EXECUTE … TO authenticated;`

**HANDOFF:** aplicar en el SQL editor.
**Verificar:** como authenticated, llamar la RPC con perfil verificado sin plan → `ok:true` y `visible_hasta = now()+12h`; segunda llamada → error "ya se usó"; intentar `UPDATE escorts SET trial_empezo_at = NULL` desde el cliente → revertido por el guard.

**Commit:** `feat(db): trial de 12 horas con guard de columna y activate_slot limpiando trial`

### Tarea 11 — Front del trial en `dashboard/fotos.html` (+ `plan.html`)

**`dashboard/fotos.html`:**
1. Después del fetch actual (línea 77), SELECT directo al patrón de `plan.html:57`: `escorts.select('activa, visible_hasta, trial_empezo_at').eq('user_id', user.id).single()`.
2. Derivar estados:
   - `planActivo = activa && visible_hasta >= now()`
   - `esTrial = planActivo && trial_empezo_at` (trial vigente)
   - `trialUsado = !!trial_empezo_at && !planActivo` (vencido o ya usado)
3. **`trialUsado`** → ocultar `#upload-area`, mostrar banner (`patrón #verif-gate`): *"Tu prueba de 12 horas terminó: tu perfil dejó de verse y tu foto fue eliminada. Activá un plan para publicar de nuevo."* + link `/dashboard/plan.html`.
4. **`!planActivo && !trialUsado`** → flujo de trial:
   - Nuevo `#trial-gate` (patrón `#consent-gate`, líneas 42–58): *"Tu foto se publicará durante 12 horas. Pasado ese tiempo se eliminará y tu perfil dejará de verse hasta que contrates un plan."* + checkbox "Entendí" → botón habilita la subida.
   - En los handlers `change` y `drop`, **antes de cada archivo**: si `uploadHelpers`-count local ≥ 1 → bloquear con upsell *"Subí más fotos y aparecé en TOP VIP — elegí un plan"* + link `/dashboard/plan.html` (no sube nada); si es la primera → exigir gate aceptado → `rpc('activar_trial_12h')` → si `ok` subir el archivo; si error → `alert(error)`.
   - Refrescar el contador tras cada subida (selección múltiple: verificar por archivo).
5. **`esTrial`** → subida normal pero con el mismo límite de 1 foto + upsell (el reloj ya corre; re-subida tras borrar → la RPC responde `ok` sin resetear).
6. **`planActivo && !trialUsado`** → sin cambios (ilimitado, como hoy).

**`dashboard/plan.html`** (detalle de la Tarea 8.7): en la rama "Perfil vencido" (línea 148), si `trial_empezo_at` → mensaje específico: *"Tu prueba de 12 horas terminó. Activá un plan para volver a aparecer."*

**Commit:** `feat(trial): aviso de 12 horas, limite de 1 foto y upsell a planes`

### Tarea 12 — Edge function `cron-expirar-trial`

**Archivo nuevo:** `supabase/functions/cron-expirar-trial/index.ts` — molde de `cron-resumen-kyc/index.ts` (guard `X-Cron-Key === CRON_SECRET`; mismos secrets).

Lógica (service role, idempotente):
1. `admin.from('escorts').select('id').eq('activa', true).not('trial_empezo_at', 'is', null).lt('visible_hasta', new Date().toISOString())`
2. Por cada escort:
   - `admin.storage.from('escort-photos').list(escort.id)` → `remove()` de todas las entradas (los trials tienen ≤1 foto; si `list` devuelve >100, paginar — shortcut: trials nunca superan el límite de 1, subirlo a pageSize 1000).
   - `admin.from('photos').delete().eq('escort_id', id)`
   - `admin.from('escorts').update({activa: false}).eq('id', id)`
3. Responder `{ok, procesados, fotosBorradas}`.

**HANDOFF:** deploy + programar el schedule **cada 10 minutos** en el mismo lugar donde está programado `cron-resumen-kyc`, con header `X-Cron-Key` = valor de `CRON_SECRET`.

**Commit:** `feat(cron): expirar trial — borra fotos del bucket y desactiva perfil`

### Tarea 13 — Verificación Fase 3 + push

1. **HANDOFF usuario:** aplicar 025; deploy `cron-expirar-trial`; programar schedule.
2. Push → deploy.
3. **Reloj acelerado:** con un perfil de prueba en trial, `UPDATE escorts SET visible_hasta = now() - interval '1 minute' WHERE id = '...';` (SQL editor) → esperar/invocar la cron → verificar: objeto borrado del bucket (URL pública → 404), fila `photos` borrada, `activa=false`, home y `/mujeres` sin el perfil.
4. Upsell: segunda foto → bloqueo con mensaje + link a plan.
5. Pago aprobado durante trial → perfil sigue visible, `trial_empezo_at` queda `NULL`, cron ya no lo toca.
6. Regresión: perfil pagado normal no es afectado por la cron.

---

## FASE 4 — Home

### Tarea 14 — Secciones TOP VIP y RECOMMENDADOS

**`js/gallery.js`:**
- `async fetchEscorts(categoria = null, { excluirTrial = false } = {})` — si `excluirTrial`, agregar `.is('trial_empezo_at', null)` a la query (antes del `order`). Las páginas de categoría llaman igual que hoy (sin cambios).

**`index.html`:**
1. Línea 190: `fetchEscorts(null, { excluirTrial: true })`.
2. Renombrar secciones:
   - "Destacadas" (línea 165) → **"TOP VIP"**, subtítulo "Los perfiles que compraron el plan de 1 mes."
   - "Explorar" (línea 173) → **"RECOMMENDADOS"**, subtítulo "Perfiles verificados recomendados para vos."
3. Lógica existente ya separa `destacada` (TOP VIP) y el resto (RECOMMENDADOS) — solo ajustar: si `resto.length === 0` ocultar la sección `.explore` (patrón `hidden` del `#featured-section`); al escribir en el buscador, volver a mostrarla (los resultados de búsqueda se renderizan ahí).
4. Trial nunca aparece: queda garantizado por `excluirTrial` (el dataset del buscador sale de la misma query).

**Verificar:** con 0 pagos → home sin ninguna de las 2 secciones; con 1 pago de 1 mes → TOP VIP + RECOMMENDADOS; con pago de 1 semana → solo RECOMMENDADOS; con trial activo → visible en `/mujeres`, invisible en home (incluso buscando por nombre desde el hero).

**Commit:** `feat(home): secciones TOP VIP y RECOMMENDADOS sin perfiles de prueba`

### Tarea 15 — Verificación final + push

1. Push → deploy.
2. Smoke test completo: home (secciones on/off), 4 categorías, perfil, plan.html, fotos.html, login, denuncias, pagos panel.
3. GSC: re-enviar sitemap (15 URLs) si cambió.
4. Resumen final al usuario con lo que quedó HANDOFF pendiente.

---

## Self-review del plan

- [x] Cada tarea tiene archivos concretos y verificación.
- [x] Contradicciones del spec resueltas y anotadas en "Notas técnicas" (INSERT policy existente → RPC se mantiene por monto/días server-side; `aprobar_pago` → `activate_slot` directo).
- [x] Guard 013 contemplado para las 2 columnas afectadas (bypass en la RPC + congelar `trial_empezo_at`).
- [x] Riesgos del incidente `eea78b0`: ninguna regla apunta a `.html`; `_redirects` minimalista.
- [x] HANDOFFs explícitos: 2 migraciones, 2 deploys de functions, 1 schedule.
- [x] Sin cambios a RLS, KYC, robots.txt, noindex, `crear-pago`/`webhook` (quedan sin usar, no se borran).
- [x] Límite de 1 foto verificado en cliente y en server (count en la RPC).
- [ ] Ejecución: falta elegir método (ver abajo).

## Handoff — método de ejecución

El plan está listo para ejecutar. Opciones:

1. **Subagent-driven** (recomendado): despacho un subagente por tarea/fase con el plan como contexto; yo reviso cada resultado antes de pasar a la siguiente.
2. **Native (en esta sesión):** ejecuto las tareas yo, de a una, con tu revisión entre fases.

¿Con cuál seguimos?
