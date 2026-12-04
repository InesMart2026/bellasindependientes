// Edge Function: panel de aprobación manual de pagos por link (migración 024).
// Se abandona Checkout Pro: cada plan tiene un link de pago fijo y la escort
// avisa con un comprobante (registrar_pago_link lo deja en mp_payment_id).
// La dueña revisa esa cola desde dashboard/pagos.html y aprueba o rechaza.
//
// Autentica con la misma clave admin compartida (X-Admin-Key) que
// admin-kyc/admin-reports. No la usa el público: la clave la ingresa
// el admin en el panel y viaja solo en el header.
//
// Acciones (campo `accion` del body):
//   'listar'   → devuelve los pagos pendientes con perfil y paquete
//   'resolver' → aprueba o rechaza un pago (pago_id + aprobar:bool)
//
// Aprobar llama a activate_slot (la misma que usaba el webhook): suma los
// días del paquete al slot y deja el pago en 'approved'. El comprobante que
// escribió la clienta se conserva en mp_payment_id.
//
// Secrets requeridos:
//   ADMIN_API_KEY    → clave larga y aleatoria (la misma que admin-reports)
//   SB_URL           → URL del proyecto Supabase
//   SB_SERVICE_ROLE  → service_role key (bypassa RLS)

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, x-admin-key, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });

  try {
    // Autorización admin por clave compartida, en tiempo constante.
    const adminKey = Deno.env.get('ADMIN_API_KEY') ?? '';
    const provided = req.headers.get('x-admin-key') ?? '';
    if (!adminKey || !constantTimeEquals(adminKey, provided)) {
      return json({ error: 'no autorizado' }, 401);
    }

    const body = await req.json().catch(() => ({}));
    const accion = typeof body.accion === 'string' ? body.accion : 'listar';

    const admin = createClient(
      Deno.env.get('SB_URL')!,
      Deno.env.get('SB_SERVICE_ROLE')!,
    );

    if (accion === 'listar') {
      const { data, error } = await admin
        .from('pagos')
        .select('*, escorts(nombre, slug), packages(nombre)')
        .eq('status', 'pending')
        .order('created_at');
      if (error) {
        console.error('pagos listar error:', error);
        return json({ error: 'no se pudo leer la cola' }, 500);
      }
      return json({ ok: true, pagos: data ?? [] });
    }

    if (accion === 'resolver') {
      const pagoId = typeof body.pago_id === 'string' ? body.pago_id : '';
      const aprobar = body.aprobar === true;
      if (!pagoId) return json({ error: 'pago_id requerido' }, 400);

      if (aprobar) {
        // Doble chequeo de estado acá y en el UPDATE de rechazo: dos admins
        // en el panel no pueden resolver el mismo pago dos veces.
        const { data: pago, error } = await admin
          .from('pagos')
          .select('*')
          .eq('id', pagoId)
          .maybeSingle();
        if (error) {
          console.error('pagos leer error:', error);
          return json({ error: 'no se pudo leer el pago' }, 500);
        }
        if (!pago) return json({ error: 'pago no encontrado' }, 404);
        if (pago.status !== 'pending') return json({ error: 'ya no está pendiente' }, 409);

        // El RLS permite insertar un pending con dias/monto arbitrarios, así que
        // los valores del row no son confiables: se rederivan del paquete.
        const { data: pkg, error: pkgErr } = await admin
          .from('packages')
          .select('dias, horas, precio_total')
          .eq('id', pago.package_id)
          .maybeSingle();
        if (pkgErr) {
          console.error('packages leer error:', pkgErr);
          return json({ error: 'no se pudo leer el paquete' }, 500);
        }
        if (
          !pkg ||
          pago.dias !== pkg.dias ||
          (pago.horas ?? 0) !== (pkg.horas ?? 0) ||
          Number(pago.monto) !== Number(pkg.precio_total)
        ) {
          return json({ error: 'el pago no coincide con el paquete' }, 409);
        }

        // El comprobante escrito por la clienta se conserva: activate_slot
        // guarda mp_payment en mp_payment_id.
        const { error: rpcErr } = await admin.rpc('activate_slot', {
          pago_id: pagoId,
          mp_payment: pago.mp_payment_id || 'link_mp',
        });
        if (rpcErr) {
          console.error('activate_slot error:', rpcErr);
          return json({ error: 'no se pudo aprobar' }, 500);
        }
        return json({ ok: true });
      }

      // Rechazar: solo si sigue pendiente (count 0 = ya resuelto por otro).
      const { error, count } = await admin
        .from('pagos')
        .update({ status: 'rejected' }, { count: 'exact' })
        .eq('id', pagoId)
        .eq('status', 'pending');
      if (error) {
        console.error('pagos rechazar error:', error);
        return json({ error: 'no se pudo rechazar' }, 500);
      }
      if (!count) return json({ error: 'ya no está pendiente' }, 409);
      return json({ ok: true });
    }

    return json({ error: 'acción desconocida' }, 400);
  } catch (err) {
    console.error(err);
    return json({ error: 'error interno' }, 500);
  }
});

function constantTimeEquals(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, 'Content-Type': 'application/json' },
  });
}
