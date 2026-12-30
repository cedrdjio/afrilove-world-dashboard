# AfriLoveWorld — Dashboard
Angular 22 + TypeScript, Hono/Node.js, PostgreSQL. L’interface conserve son design, thème clair par défaut. La console ne contacte ni Supabase ni une fonction Neon depuis le navigateur.

## Architecture
- `src/app` : écrans Angular, TanStack Query, guard et client API HTTP.
- `server/app.mjs` : API indépendante, sessions admin opaques en cookie HttpOnly, vérification des rôles à chaque requête, liste fermée des procédures SQL paramétrées.
- `server/index.mjs` : serveur Node portable ; `api/index.mjs` : adaptateur Vercel.
- `db/001-admin.sql` : migration additive sur la base de l’application mobile. `db/000-existing-admin-routines.sql` contient l’export des procédures historiques (sans données) pour une restauration PostgreSQL portable. Un dump de schéma et de données autorisé reste nécessaire pour transférer la base complète. Le rôle dédié `afrilove_admin_api` ne doit jamais être livré au client.
- Neon fournit PostgreSQL et le stockage S3 privé ; le dashboard existant utilisait un rafraîchissement périodique, non des abonnements realtime. Actualisation toutes les 30 s des données actives.
- `server/worker.mjs` : ordonnanceur portable pour les notifications, exécutable sur un serveur Node. Sur Vercel, le passage quotidien est prévu à 05:00 UTC ; le worker portable permet un passage chaque minute. Le traitement est idempotent.

## Démarrage
1. `npm ci`
2. Appliquer `db/001-admin.sql` puis `db/002-independent-staff.sql` en tant que propriétaire sur une branche de test, définir le mot de passe du rôle dédié via un outil sécurisé, puis déployer sur la base partagée après validation.
3. Copier `.env.example` vers `.env`, configurer DATABASE_URL, ADMIN_ORIGIN, MOBILE_ORIGIN et les identifiants S3. Ne pas committer les secrets.
4. `npm run server` puis `npm start`. Angular proxy /api vers :3001.
5. `npm run test:api` et `npm run build`.
6. Optionnel : `node --env-file=.env server/worker.mjs` (ou un cron réellement configuré).

## Comptes et protection
Les comptes de service sont indépendants des comptes clients (migration `db/002-independent-staff.sql`). Les e-mails et les credentials sont dans `afrilove_admin.staff` et `afrilove_admin.staff_credentials`, les mots de passe hachés par `better-auth/crypto`. Le super-administrateur crée un compte avec un rôle et un mot de passe temporaire ; le changement est obligatoire à la première connexion. Les anciens rattachements clients sont désactivés sans supprimer les profils. Les ancres techniques sans e-mail, credential ni profil dans `auth.users` servent exclusivement aux clés étrangères historiques (audit/support). Aucune connexion à l’app mobile ni récupération de mot de passe client pour les comptes administratifs. Les sessions admin sont indépendantes et durent 12 h. Ni les messages privés ni les KYC ne sont mis en cache hors ligne.

## Limites explicites
- Annulation d’abonnement ≠ remboursement financier : le remboursement réel doit être effectué par le prestataire; aucun faux remboursement ne sera enregistré.
- La suppression de compte suit le mobile (suppression logique et révocation des sessions, conservation des traces d’audit).
- Les réglages et catalogues sont enregistrés dans PostgreSQL ; les flags, modèles et promotions ne modifieront les parcours mobiles que si les consommateurs du mobile les utilisent.
- Les données financières ne comptent que les transactions confirmées, exprimées en valeur tarifaire d’origine (EUR).
