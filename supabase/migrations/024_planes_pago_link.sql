-- Migración: planes de pago por link MercadoPago + RPC de comprobante.
--
-- Contexto (spec nacional-planes-trial-home, D6/D8):
--   - Se abandona el Checkout Pro (crear-pago/webhook): cada plan tiene un
--     link de pago fijo y la escort avisa con un comprobante que la dueña
--     aprueba desde el panel (edge function admin-pagos, Task 6).
--   - Se elimina el sistema de invitaciones a nivel función: las RPC
--     canjear_invitacion / aplicar_credito_gratis pierden EXECUTE.
--
-- Idempotente: el INSERT de paquetes está guardado por link_pago IS NOT NULL
-- y el UPDATE de desactivación es un no-op si ya corrió.

-- ─────────────────────────────────────────────────────────────
-- 1. Columna de link en los paquetes (los viejos quedan en NULL)
-- ─────────────────────────────────────────────────────────────
ALTER TABLE packages ADD COLUMN IF NOT EXISTS link_pago TEXT;

-- ─────────────────────────────────────────────────────────────
-- 2. Los 3 planes nuevos (con link). Sin DELETE: los viejos se
--    desactivan abajo y el histórico de pagos (FK) se preserva.
--    destacada=true solo en "1 mes": activate_slot lo copia al perfil
--    y eso separa TOP VIP de RECOMMENDADOS en el home.
-- ─────────────────────────────────────────────────────────────
INSERT INTO packages (nombre, dias, horas, precio_total, precio_dia, destacada, activo, orden, link_pago)
SELECT * FROM (VALUES
  ('1 semana',  7,  0, 10000, 1428.57, false, true, 10, 'https://mpago.la/1wgFaKM'),
  ('2 semanas', 14, 0, 20000, 1428.57, false, true, 20, 'https://mpago.la/2rZmDxW'),
  ('1 mes',     30, 0, 30000, 1000,    true,  true, 30, 'https://mpago.la/2B462G7')
) AS v(nombre, dias, horas, precio_total, precio_dia, destacada, activo, orden, link_pago)
WHERE NOT EXISTS (SELECT 1 FROM packages WHERE link_pago IS NOT NULL);

-- ─────────────────────────────────────────────────────────────
-- 3. Desactivar todo lo demás (horas, 1 día, invitación, planes viejos):
--    lo que esté activo sin link no se puede contratar por el flujo nuevo.
-- ─────────────────────────────────────────────────────────────
UPDATE packages
SET activo = false
WHERE activo = true AND link_pago IS NULL;

-- ─────────────────────────────────────────────────────────────
-- 4. registrar_pago_link — la escort avisa que pagó por el link.
--
--    Seguridad: el monto y los días salen SIEMPRE de la fila del paquete,
--    nunca del cliente — si el insert fuera directo desde el navegador,
--    podría mandar dias=9999 y activate_slot lo respetaría.
--    (pagos sí tiene política INSERT, pero igual la RPC centraliza la
--    validación del paquete y del comprobante.)
-- ─────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION registrar_pago_link(p_package_id UUID, p_comprobante TEXT)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public AS $$
DECLARE
  uid UUID;
  eid UUID;
  pkg RECORD;
BEGIN
  uid := auth.uid();
  IF uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no autenticado');
  END IF;

  SELECT id INTO eid FROM escorts WHERE user_id = uid;
  IF eid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'no tenés un perfil propio');
  END IF;

  IF p_comprobante IS NULL OR trim(p_comprobante) = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'falta el comprobante');
  END IF;

  SELECT * INTO pkg FROM packages
  WHERE id = p_package_id AND activo = true AND link_pago IS NOT NULL;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'plan no disponible');
  END IF;

  -- Un solo pago en revisión a la vez: la dueña lo rechaza desde el
  -- panel (estado rejected) para destrabar el siguiente intento.
  IF EXISTS (SELECT 1 FROM pagos WHERE escort_id = eid AND status = 'pending') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'ya tenés un pago en revisión');
  END IF;

  INSERT INTO pagos (escort_id, package_id, monto, dias, mp_payment_id, status)
  VALUES (eid, pkg.id, pkg.precio_total, pkg.dias, trim(p_comprobante), 'pending');

  RETURN jsonb_build_object('ok', true);
END;
$$;

REVOKE ALL ON FUNCTION registrar_pago_link(UUID, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION registrar_pago_link(UUID, TEXT) TO authenticated;

-- ─────────────────────────────────────────────────────────────
-- 5. Invitaciones fuera de servicio a nivel función (D8).
--    No se borran las tablas ni los paquetes: solo nadie puede invocar
--    las RPC desde anon/authenticated.
-- ─────────────────────────────────────────────────────────────
REVOKE ALL ON FUNCTION canjear_invitacion(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION aplicar_credito_gratis() FROM PUBLIC, anon, authenticated;
