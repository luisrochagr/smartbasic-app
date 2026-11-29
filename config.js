// Rellena estos dos datos desde Supabase → Project Settings → API.
// La "anon public key" está hecha para ir en el navegador: los permisos
// los protege la base de datos (RLS), no esta clave.
window.SB_CONFIG = {
  url: 'https://jlzwbrysubwgwpacijqt.supabase.co',
  anonKey: 'sb_publishable_OgjvUBBVfXJRZcu1V-cuLA_6CM_viiM',
  // Los dos usuarios que creas en Supabase → Authentication → Users.
  // El PIN de cada uno es su contraseña (mínimo 6 dígitos).
  ownerEmail: 'dueno@smartbasic.app',
  sellerEmail: 'vendedor@smartbasic.app'
};
