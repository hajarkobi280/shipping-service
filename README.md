# Shipping Service
Projet e-commerce en microservices (TP MSOA).

Le service [Shipping](shipping/README.md) fournit l'API d'expédition sur le port 8086,
consomme les demandes RabbitMQ et publie les événements Kafka.

```powershell
cd shipping
.\mvnw.cmd verify
# Au premier lancement, copier .env.example dans .env et renseigner les deux mots de passe du lab.
docker compose up -d --build
```

L'infrastructure de l'équipe doit fournir le réseau `msoa-lab_default`, Orders,
RabbitMQ, Kafka et Gateway. Auth est nécessaire pour consulter la liste authentifiée.
La documentation du service détaille la configuration et les tests reproductibles.
