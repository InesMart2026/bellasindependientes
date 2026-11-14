// Edge Function: expiración de trials de 12h.
// Corre por schedule (cada 10 minutos). Para cada perfil con trial activo
// vencido (trial_empezo_at NOT NULL y visible_hasta < ahora): borra
// físicamente sus fotos del bucket escort-photos, borra sus filas de
// photos y desactiva el perfil (activa=false). La RLS ya lo oculta por
// visible_hasta; esto limpia el estado y elimina la foto.
//
// Idempotente: re-correrla no rompe — el select solo toma perfiles con
// activa=true y visible_hasta vencida; tras el update ya no vuelven.
// Si un paso falla a mitad de un perfil, ese perfil queda como está y se
// reintenta en el próximo run.
//
// Se protege con un secreto compartido en el header X-Cron-Key para que solo
// el scheduler la dispare (no queda expuesta como endpoint público útil).
//
// Secrets: CRON_SECRET, SB_URL, SB_SERVICE_ROLE

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

Deno.serve(async (req) => {
  // Solo el scheduler, con el secreto correcto.
  const cronKey = Deno.env.get('CRON_SECRET') ?? '';
  const provided = req.headers.get('x-cron-key') ?? '';
  if (!cronKey || cronKey !== provided) {
    return new Response('no autorizado', { status: 401 });
  }

  try {
    const admin = createClient(
      Deno.env.get('SB_URL')!,
      Deno.env.get('SB_SERVICE_ROLE')!,
    );

    const { data: escorts, error } = await admin
      .from('escorts')
      .select('id')
      .eq('activa', true)
      .not('trial_empezo_at', 'is', null)
      .lt('visible_hasta', new Date().toISOString());
    if (error) {
      console.error('escorts query error:', error);
      return new Response('escorts query error', { status: 500 });
    }

    let procesados = 0;
    let fotosBorradas = 0;
    for (const escort of escorts ?? []) {
      try {
        // shortcut: los trials nunca superan el límite de 1 foto, pageSize 1000.
        const { data: files, error: listErr } = await admin.storage
          .from('escort-photos')
          .list(escort.id, { limit: 1000 });
        if (listErr) throw listErr;

        const paths = (files ?? []).map((f) => `${escort.id}/${f.name}`);
        if (paths.length) {
          const { error: removeErr } = await admin.storage
            .from('escort-photos')
            .remove(paths);
          if (removeErr) throw removeErr;
        }

        const { error: photosErr } = await admin
          .from('photos')
          .delete()
          .eq('escort_id', escort.id);
        if (photosErr) throw photosErr;

        const { error: updateErr } = await admin
          .from('escorts')
          .update({ activa: false })
          .eq('id', escort.id);
        if (updateErr) throw updateErr;

        procesados += 1;
        fotosBorradas += paths.length;
      } catch (err) {
        console.error(`escort ${escort.id} error:`, err);
        // Continúa con el resto; este perfil se reintenta en el próximo run.
      }
    }

    return new Response(JSON.stringify({ ok: true, procesados, fotosBorradas }), {
      status: 200, headers: { 'Content-Type': 'application/json' },
    });
  } catch (err) {
    console.error(err);
    return new Response('error', { status: 500 });
  }
});
