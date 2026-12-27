# Dashboard de migration

La branche migration/neon du dépôt afrilove-world-wpa contient la passerelle dans neon/. Elle doit être démarrée avant les essais. ADMIN_ORIGIN doit correspondre exactement à l'origine de cette console.

    npm ci
    npm run build -- --define 'NEON_GATEWAY="http://127.0.0.1:19102"'

Utiliser uniquement l'origine publique HTTPS de la passerelle hors test local. Les paramètres de base et les secrets de signature restent sur le serveur. La session utilise une clé distincte pour chaque passerelle. Sans NEON_GATEWAY, le build conserve la configuration précédente.

Le premier lot couvre la connexion, le contrôle du rôle, les statistiques et la consultation. Les mutations administratives, les images et les e-mails restent hors périmètre de ce test. Vérifier les droits serveur avant tout déploiement.
