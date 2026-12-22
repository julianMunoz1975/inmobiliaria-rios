import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// NEXT_PUBLIC_ además de VITE_: la integración Supabase-Vercel inyecta
// NEXT_PUBLIC_SUPABASE_URL / NEXT_PUBLIC_SUPABASE_ANON_KEY. Solo se leen
// esas claves públicas concretas en src/lib/supabase.js.
export default defineConfig({
  plugins: [react()],
  envPrefix: ['VITE_', 'NEXT_PUBLIC_'],
});
