# Sécurité de la console
- Le backend Hono se déploie sur Node.js ou Vercel ; aucun accès SQL ni jeton de stockage dans Angular.
- Compte Better Auth confirmé, profil actif et rôle admin actif obligatoires. Le serveur vérifie le rôle à chaque appel. Authentification avec cookies HttpOnly SameSite Strict, session de 12 heures, limitations de connexion persistantes en PostgreSQL.
- Le rôle PostgreSQL dédié afrilove_admin_api possède les seuls accès nécessaires aux procédures validées, aux sessions admin et à la résolution des médias.
- Les paramètres SQL sont bindés, les noms de procédures et d’arguments sont allowlistés ; origines des mutations contrôlées.
- Documents KYC privés : accès modérateur ou supérieur, référence validée par la base, réponse no-store. Aucun lien public ni stockage hors connexion.
- Déconnexion avec révocation serveur et effacement du cache client, verrou local au cas où la connexion est interrompue.
- Les secrets résident dans les variables serveur chiffrées. En local, .env est ignoré par Git.
- Réinitialisation via l’application mobile. Les administrateurs migrés sans credential doivent définir leur mot de passe ; ne jamais communiquer un mot de passe dans le dépôt.
- Les remboursements réels sont externes au dashboard tant que le prestataire ne fournit pas un workflow confirmé.

## Comptes de service indépendants
La migration 002 désactive les rattachements de rôles historiques aux clients, sans modifier les comptes mobiles. L’identité et les credentials de service sont dans le schéma privé afrilove_admin. Le cookie alw_staff_session ne fonctionne pas sur l’application mobile. Les mots de passe temporaires doivent être remplacés avant toute opération privilégiée. Les réinitialisations/révocations coupent toutes les sessions. Les ancres auth.users n’ont pas de profil, e-mail ni credential ; elles conservent les contraintes d’audit et de support.
