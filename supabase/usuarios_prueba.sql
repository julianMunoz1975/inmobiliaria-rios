-- Usuarios de prueba de Supabase Auth (uno por rol, datos sintéticos).
-- Contraseña de prueba para todas las cuentas: Prueba2026!
-- Sin confirmación ni recuperación por correo: quedan confirmados al crearlos.
-- El rol NO va en user_metadata: lo asigna seed.sql en public.perfiles
-- (ejecutar este archivo ANTES de seed.sql, o volver a ejecutar seed.sql después).
-- Idempotente: si el correo ya existe en Auth, no lo duplica ni le cambia la clave.

create extension if not exists pgcrypto with schema extensions;

do $$
declare
  v_usuario record;
  v_id uuid;
begin
  for v_usuario in
    select * from (values
      ('administracion@inmobiliaria-rios.test', 'Administración de prueba'),
      ('compras@inmobiliaria-rios.test', 'Compras de prueba'),
      ('encargado.rambla@inmobiliaria-rios.test', 'Encargado Rambla de prueba'),
      ('proveedor.electricidad@inmobiliaria-rios.test', 'Proveedor electricidad de prueba'),
      ('copropietario@inmobiliaria-rios.test', 'Copropietario de prueba'),
      ('inquilino@inmobiliaria-rios.test', 'Inquilino de prueba')
    ) as t(email, nombre)
  loop
    select id into v_id from auth.users where lower(email) = v_usuario.email;
    if v_id is null then
      v_id := gen_random_uuid();
      insert into auth.users (
        instance_id, id, aud, role, email, encrypted_password,
        email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
        created_at, updated_at,
        confirmation_token, recovery_token, email_change_token_new, email_change
      ) values (
        '00000000-0000-0000-0000-000000000000', v_id, 'authenticated', 'authenticated',
        v_usuario.email,
        extensions.crypt('Prueba2026!', extensions.gen_salt('bf')),
        now(),
        '{"provider":"email","providers":["email"]}'::jsonb,
        jsonb_build_object('nombre', v_usuario.nombre),
        now(), now(), '', '', '', ''
      );
      insert into auth.identities (
        id, user_id, provider_id, identity_data, provider,
        last_sign_in_at, created_at, updated_at
      ) values (
        gen_random_uuid(), v_id, v_id::text,
        jsonb_build_object('sub', v_id::text, 'email', v_usuario.email, 'email_verified', true),
        'email', now(), now(), now()
      );
    end if;
  end loop;
end;
$$;
