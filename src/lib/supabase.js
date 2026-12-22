import { createClient } from '@supabase/supabase-js';

// Solo clave pública. Sin variables, la app corre en modo demo con semilla sintética
// para poder verse en la previsualización; con VITE_SUPABASE_URL/ANON_KEY usa Supabase Auth + RLS.
const url = import.meta.env.VITE_SUPABASE_URL;
const anon = import.meta.env.VITE_SUPABASE_ANON_KEY;
export const supabaseConfigurado = Boolean(url && anon && !url.includes('tu-proyecto'));
export const supabase = supabaseConfigurado ? createClient(url, anon) : null;
