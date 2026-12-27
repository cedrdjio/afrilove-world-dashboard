// Défini au build via ng build --define ... . Aucune clé privée côté navigateur.
declare const NEON_GATEWAY: string | undefined;
const gateway = typeof NEON_GATEWAY === 'undefined' ? undefined : NEON_GATEWAY;
if (gateway !== undefined) {
  const url = new URL(gateway);
  if (gateway !== url.origin || (url.protocol !== 'https:' &&
    !(url.protocol === 'http:' && ['localhost', '127.0.0.1'].includes(url.hostname)))) {
    throw new Error('NEON_GATEWAY doit être une origine HTTPS ou locale');
  }
}
export const environment = {
  neon: !!gateway,
  supabaseUrl: gateway ?? 'https://xhpwmondzarbnzciruis.supabase.co',
  supabaseKey: gateway ? 'alw-public' : 'sb_publishable_m7deqa--hK3BofZbiTzcuQ_6Q1wrzyn',
};
