#!/usr/bin/env bash
# Arma supabase/instalar-en-sql-editor.sql: migraciones en orden +
# usuarios de prueba + seed + verificación, listo para pegar en el
# SQL Editor del panel de Supabase y ejecutar una sola vez.
set -euo pipefail
cd "$(dirname "$0")/.."
salida="supabase/instalar-en-sql-editor.sql"
{
  echo "-- ============================================================"
  echo "-- Inmobiliaria Ríos — instalación completa en Supabase"
  echo "-- Pegar TODO este archivo en SQL Editor y pulsar Run (una vez)."
  echo "-- Orden: 9 migraciones + usuarios de prueba + seed + verificación."
  echo "-- Cuentas de prueba: ver README (contraseña Prueba2026!)."
  echo "-- ============================================================"
  for f in supabase/migrations/*.sql; do
    echo; echo "-- >>> $f"; echo; cat "$f"
  done
  echo; echo "-- >>> supabase/usuarios_prueba.sql"; echo; cat supabase/usuarios_prueba.sql
  echo; echo "-- >>> supabase/seed.sql"; echo; cat supabase/seed.sql
  echo; echo "-- >>> supabase/tests/verificacion.sql"; echo; cat supabase/tests/verificacion.sql
} > "$salida"
echo "$salida $(wc -c < "$salida") bytes, $(wc -l < "$salida") líneas"
