-- Migración: trial de 12 horas para perfiles verificados sin plan.
--
-- Contexto (spec nacional-planes-trial-home, F3):
--   · Una escort verificada sin plan activo puede publicar UNA foto y su
--     perfil queda visible 12 horas (trial). La distinción trial/pago vive
--     en trial_empezo_at: NULL = no es trial; con valor = trial activo o
--     ya usado.
--   · Debe correr DESPUÉS de 024_planes_pago_link.sql (packages/pagos y la
--     RPC registrar_pago_link ya deben existir).
--
-- Piezas:
--   1. Columna escorts.trial_empezo_at.
--   2. guard_protected_columns(): copia de 013 + trial_empezo_at congelada
--      para el cliente (sin esto el navegador podría limpiarla y repetir
--      el trial infinitamente).
--   3. activate_slot(): copia de 008 (definición más nueva) + trial_empezo_at
--      = NULL al aprobar un pago (deja de ser trial; GREATEST ya garantiza
--      continuidad de visible_hasta).
--   4. RPC activar_trial_12h(): SECURITY DEFINER, un solo trial por perfil,
--      solo con 0 fotos, solo sin plan vigente.
--
-- Idempotente: ALTER TABLE … IF NOT EXISTS + CREATE OR REPLACE FUNCTION.

-- ── 1. Columna de trial ────────────────────────────────────────────
ALTER TABLE escorts ADD COLUMN IF NOT EXISTS trial_empezo_at TIMESTAMPTZ;

COMMENT ON COLUMN escorts.trial_empezo_at IS
  'NULL = no es trial; con valor = trial activo o ya usado';

-- ── 2. Guard: trial_empezo_at queda congelada para el cliente ──────
-- Cuerpo copiado de 013_accept_terms_bypass_guard.sql + 1 línea.
CREATE OR REPLACE FUNCTION guard_protected_columns() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
  -- service_role bypassa RLS y corre con otro rol → se le permite todo.
  IF current_setting('request.jwt.claims', true)::jsonb->>'role' = 'service_role' THEN
    RETURN NEW;
  END IF;

  -- Las RPC SECURITY DEFINER confiables (accept_terms) prenden este flag
  -- por transacción antes de tocar las columnas congeladas. El navegador
  -- no puede setearlo: no ejecuta esas funciones ni tiene SET a mano.
  IF current_setting('app.bypass_guard', true) = 'on' THEN
    RETURN NEW;
  END IF;

  NEW.estado_verificacion    := OLD.estado_verificacion;
  NEW.activa                 := OLD.activa;
  NEW.visible_hasta          := OLD.visible_hasta;
  NEW.destacada              := OLD.destacada;
  NEW.bloqueada              := OLD.bloqueada;
  NEW.bloqueada_motivo       := OLD.bloqueada_motivo;
  NEW.bloqueada_at           := OLD.bloqueada_at;
  NEW.consentimiento_fotos   := OLD.consentimiento_fotos;
  NEW.consentimiento_at      := OLD.consentimiento_at;
  NEW.acuerdo_legal          := OLD.acuerdo_legal;
  NEW.acuerdo_legal_at       := OLD.acuerdo_legal_at;
  NEW.acuerdo_legal_version  := OLD.acuerdo_legal_version;
  NEW.trial_empezo_at        := OLD.trial_empezo_at;
  RETURN NEW;
END;
$$;

-- ── 3. activate_slot: aprobar un pago termina el trial ─────────────
-- Cuerpo copiado de 008_pay_per_hour.sql (definición más nueva) + 1 línea.
CREATE OR REPLACE FUNCTION activate_slot(pago_id UUID, mp_payment TEXT)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
  p RECORD;
  base TIMESTAMPTZ;
  vencido BOOLEAN;
  por_hora BOOLEAN;
  duracion INTERVAL;
BEGIN
  SELECT * INTO p FROM pagos WHERE id = pago_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'pago no encontrado'; END IF;
  IF p.status = 'approved' THEN RETURN; END IF; -- idempotente

  por_hora := COALESCE(p.horas, 0) > 0;
  duracion := CASE
    WHEN por_hora THEN (p.horas || ' hours')::interval
    ELSE (p.dias || ' days')::interval
  END;

  -- Si el slot sigue vigente, sumamos desde el vencimiento actual.
  -- Si ya venció (o nunca pagó), contamos desde ahora.
  SELECT GREATEST(COALESCE(visible_hasta, now()), now()),
         COALESCE(visible_hasta, now()) <= now()
    INTO base, vencido
    FROM escorts WHERE id = p.escort_id;

  UPDATE escorts
    SET activa = true,
        trial_empezo_at = NULL,
        visible_hasta = base + duracion,
        destacada = destacada OR (SELECT destacada FROM packages WHERE id = p.package_id),
        -- Comprar días saca el perfil del fondo del listado. Comprar horas
        -- solo lo manda al fondo si no tenía días vigentes que preservar.
        slot_por_hora = CASE
          WHEN NOT por_hora THEN false
          WHEN vencido THEN true
          ELSE slot_por_hora
        END
    WHERE id = p.escort_id;

  UPDATE pagos
    SET status = 'approved', mp_payment_id = mp_payment, approved_at = now()
    WHERE id = pago_id;
END;
$$;

-- ── 4. RPC activar_trial_12h() ─────────────────────────────────────
CREATE OR REPLACE FUNCTION activar_trial_12h()
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public AS $$
DECLARE
  v_uid    UUID;
  v_eid    UUID;
  v_estado TEXT;
  v_activa BOOLEAN;
  v_hasta  TIMESTAMPTZ;
  v_trial  TIMESTAMPTZ;
BEGIN
  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no autenticado');
  END IF;

  SELECT id, estado_verificacion, activa, visible_hasta, trial_empezo_at
    INTO v_eid, v_estado, v_activa, v_hasta, v_trial
    FROM escorts
   WHERE user_id = v_uid;

  IF v_eid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'perfil inexistente');
  END IF;

  IF v_estado <> 'verificado' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'verificá tu identidad primero');
  END IF;

  IF v_activa AND v_hasta IS NOT NULL AND v_hasta >= now() THEN
    IF v_trial IS NOT NULL THEN
      -- Trial vigente: re-subir tras borrar la foto NO resetea el reloj.
      RETURN jsonb_build_object('ok', true, 'trial', true);
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'ya tenés un plan activo');
  END IF;

  IF v_trial IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'tu prueba de 12 horas ya se usó');
  END IF;

  -- Cinturón server-side del límite de 1 foto del trial.
  IF (SELECT count(*) FROM photos WHERE escort_id = v_eid) > 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'ya tenés fotos publicadas — subí una sola foto en el trial');
  END IF;

  PERFORM set_config('app.bypass_guard', 'on', true);

  UPDATE escorts
     SET activa = true,
         visible_hasta = now() + interval '12 hours',
         trial_empezo_at = now()
   WHERE id = v_eid;

  RETURN jsonb_build_object('ok', true, 'trial', true);
END;
$$;

REVOKE ALL ON FUNCTION activar_trial_12h() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION activar_trial_12h() TO authenticated;
