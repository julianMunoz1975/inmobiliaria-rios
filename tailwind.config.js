/** @type {import('tailwindcss').Config} */
export default {
  content: ['./index.html', './src/**/*.{js,jsx}'],
  theme: { extend: {
    colors: { profundo:'#17324D', acero:'#4F6D8A', niebla:'#E9EEF2', ambar:'#F2A541', rojo:'#B33A3A', verde:'#2E7D5B', tinta:'#1B1F24' },
    fontFamily: { titulo:['"IBM Plex Sans"','sans-serif'], texto:['"Source Sans 3"','sans-serif'] }
  } },
  plugins: []
};
