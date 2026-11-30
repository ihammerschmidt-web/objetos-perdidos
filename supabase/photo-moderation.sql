-- =====================================================================
-- fiubaLost - control automático de fotos + encontrados para cualquier usuario
-- Ejecutar en: Supabase > SQL Editor > New query > Run
-- Es seguro correrlo más de una vez. Reemplaza a supabase/allow-found-for-all.sql.
-- Después hay que desplegar la función supabase/functions/moderate-photo (ver README).
-- =====================================================================

-- Cualquier usuario con cuenta publica "lost" o "found".
drop policy if exists "items_insert" on public.items;
create policy "items_insert" on public.items
  for insert to authenticated
  with check (created_by = auth.uid());

drop policy if exists "items_update" on public.items;
create policy "items_update" on public.items
  for update to authenticated
  using (created_by = auth.uid() or public.is_staff())
  with check (created_by = auth.uid() or public.is_staff());

-- ---------------------------------------------------------------------
-- Control automático de fotos
-- ---------------------------------------------------------------------
-- 1) Bucket PRIVADO donde se suben las fotos para ser revisadas.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('item-photos-pending', 'item-photos-pending', false, 5242880,
        array['image/jpeg', 'image/png', 'image/webp', 'image/gif'])
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "pending_subida_propia" on storage.objects;
create policy "pending_subida_propia" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'item-photos-pending'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

-- 2) El bucket PÚBLICO ya no acepta subidas directas desde la app:
--    solo la función "moderate-photo" (con clave de servicio) puede escribir ahí.
drop policy if exists "fotos_subida_propia" on storage.objects;

-- 3) Registro de revisiones (también limita cuántas fotos puede revisar cada usuario por hora).
--    Sin políticas: solo lo usa la función con la clave de servicio.
create table if not exists public.photo_checks (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  verdict text not null check (verdict in ('approved', 'rejected', 'error')),
  reason text,
  created_at timestamptz not null default now()
);
create index if not exists photo_checks_user_time_idx on public.photo_checks (user_id, created_at desc);
alter table public.photo_checks enable row level security;

-- 4) Una publicación solo puede apuntar a una foto de la carpeta de su autor en el bucket público
--    (o sea, una foto que ya pasó la revisión). "not valid": no re-valida filas anteriores.
alter table public.items drop constraint if exists items_photo_url_origin;
alter table public.items
  add constraint items_photo_url_origin
  check (photo_url is null
         or photo_url like ('%/storage/v1/object/public/item-photos/' || created_by::text || '/%'))
  not valid;
