# Shipping Service

Microservice Java 21 du projet MSOA. L’API écoute sur le port 8086. Elle conserve les expéditions dans PostgreSQL, reçoit les demandes de livraison sur RabbitMQ et publie les changements de statut dans Kafka.

- [Démarrage, API et sécurité de Shipping 2.0.0](shipping/README.md)
- [Déploiement Kubernetes](shipping/k8s/)
- [Tests automatisés](https://github.com/hajarkobi280/shipping-service/actions)
