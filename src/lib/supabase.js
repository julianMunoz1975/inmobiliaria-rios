import { createClient } from '@supabase/supabase-js';

// Solo clave pública (anon/publishable). La service_role NUNCA va al navegador.
// Acepta los nombres VITE_* y los que inyecta la integración Supabase-Vercel
// (NEXT_PUBLIC_*). Sin variables, la app corre en modo demo con semilla sintética.
const url =
  import.meta.env.VITE_SUPABASE_URL ||
  import.meta.env.NEXT_PUBLIC_SUPABASE_URL;
const clavePublica =
  import.meta.env.VITE_SUPABASE_ANON_KEY ||
  import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY ||
  import.meta.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ||
  import.meta.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;

export const supabaseConfigurado = Boolean(
  url && clavePublica && !url.includes('tu-proyecto') && !clavePublica.includes('tu-clave'),
);
export const supabase = supabaseConfigurado ? createClient(url, clavePublica) : null;
