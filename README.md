# Shipping Service

[![Tests et déploiement](https://github.com/hajarkobi280/shipping-service/actions/workflows/shipping.yml/badge.svg)](https://github.com/hajarkobi280/shipping-service/actions/workflows/shipping.yml) · [Image Docker 1.2.0](https://hub.docker.com/r/hajarkobi/project-of-microservice/tags?name=shipping-v1.2.0) · [Guide technique](shipping/README.md)

**Shipping gère les expéditions d’une plateforme de commerce en ligne.** Après le paiement d’une commande, il crée le colis, enregistre l’adresse du destinataire et attribue un numéro de suivi. Il permet ensuite de consulter l’avancement de la livraison, de signaler le départ du colis et de confirmer sa réception.

Le service est écrit en **Java 21 avec Spring Boot**. Toutes les données persistantes de Shipping sont stockées dans **PostgreSQL 16**.

## Du paiement à la livraison

Prenons une commande à livrer à Casablanca. La plateforme peut transmettre la demande par RabbitMQ ou appeler directement l’API REST. Dans les deux cas, la commande correspond à une seule expédition, même si la demande est reçue plusieurs fois.

| Statut | Signification | Suite possible |
|---|---|---|
| `PREPARING` | Le colis est en préparation. | Expédier ou annuler |
| `SHIPPED` | Le colis a été remis au transporteur. | Signaler le transit |
| `IN_TRANSIT` | Le colis est en cours d’acheminement. | Confirmer la livraison |
| `DELIVERED` | Le destinataire a reçu le colis. | État final |
| `CANCELLED` | L’expédition a été annulée avant le départ. | État final |

Shipping informe le service de commandes (*Orders*) au départ du colis et à sa livraison. Une annulation reçue avant la création empêche qu’un ancien message de paiement crée le colis plus tard. Une fois le colis expédié, l’API refuse l’annulation avec le code HTTP 409.

## Architecture

```mermaid
flowchart LR
    Client["Client ou passerelle"] -->|HTTP| S["Shipping · 8086"]
    R["RabbitMQ"] -->|ShipmentRequested| S
    S <-->|Commande et statut| O["Orders"]
    S -->|Expéditions et événements| DB[("PostgreSQL · Shipping")]
    S -->|Création et changement de statut| K["Kafka"]
    K -->|Annulation de commande| S
    K --> D["Tableau de bord · 8087"]
    D --> L[("PostgreSQL · Lecture")]
```

Une modification et son événement sont enregistrés ensemble dans une transaction PostgreSQL. Si Kafka est temporairement indisponible, l’événement reste dans une table d’envoi jusqu’à sa publication. Le tableau de bord utilise sa propre base de lecture et ignore les événements déjà traités. Ses compteurs peuvent donc avoir un léger retard sur le statut du colis.

## Technologies utilisées

| Technologie | Rôle dans Shipping |
|---|---|
| Java 21, Spring Boot et Spring MVC | Exposer les routes HTTP, valider les demandes et appliquer les règles de livraison. |
| PostgreSQL 16 et Spring JDBC | Conserver les colis, empêcher les doublons et sécuriser les mises à jour simultanées. |
| RabbitMQ | Mettre les demandes d’expédition en file et les acquitter après l’écriture en base. |
| Apache Kafka | Diffuser les changements de statut, recevoir les annulations et alimenter le tableau de bord. |
| Spring Security, JWT et mTLS | Vérifier les jetons et les rôles, puis authentifier la connexion à Orders par certificat lorsque le profil mTLS est activé. |
| Docker et Docker Compose | Distribuer l’application et lancer ses dépendances dans des conteneurs. |
| Kubernetes et NGINX | Répartir les requêtes, remplacer les instances défaillantes et adapter leur nombre à la charge CPU. |
| Maven, JUnit et GitHub Actions | Compiler le projet et tester les règles métier, la sécurité et le déploiement. |

## Essayer le service en local

Il faut Git et Docker avec Docker Compose. Les commandes suivantes démarrent l’image publiée et une base PostgreSQL dédiée.

```bash
git clone https://github.com/hajarkobi280/shipping-service.git
cd shipping-service
docker compose -f shipping/compose.demo.yaml up -d --wait
```

Ouvrir [l’état du service](http://localhost:18086/health/ready) ou [l’expédition d’exemple](http://localhost:18086/api/shipments/order/order-demo-001). La démo écoute sur le port **18086** de la machine. Le service conserve son port interne **8086**.

La démo utilise le vrai service Shipping et une base PostgreSQL persistante. NGINX simule les réponses HTTP d’Orders et d’Auth, sans enregistrer les changements côté Orders. Le profil local désactive RabbitMQ et Kafka. Ce mode est réservé aux essais sur le poste local. Pour utiliser les autres services, les événements et la sécurité JWT, suivre le [guide d’intégration](shipping/README.md).

### Créer puis suivre un colis

Dans PowerShell, exécuter les commandes suivantes.

```powershell
$api = 'http://localhost:18086/api/shipments'
$body = @{
    orderId = 'demo-001'
    address = @{ name = 'Client Démo'; address = '10 rue Test'; city = 'Casablanca' }
} | ConvertTo-Json
$colis = Invoke-RestMethod -Method Post -Uri $api -ContentType 'application/json' -Body $body
$colis | Select-Object id, trackingNumber, status
Invoke-RestMethod "$api/order/demo-001"
```

Le premier appel crée un colis en préparation. Un nouvel appel avec le même identifiant renvoie le colis existant. Pour tester une autre commande, utiliser `demo-002`. L’identifiant `unpaid` simule une commande impayée.

Pour arrêter la démo en conservant ses données, exécuter `docker compose -f shipping/compose.demo.yaml down`.

## API et documentation

| Méthode | Route | Fonction |
|---|---|---|
| `POST` | `/api/shipments` | Créer l’expédition d’une commande payée. |
| `GET` | `/api/shipments/order/{orderId}` | Consulter le colis et son numéro de suivi. |
| `GET` | `/api/shipments` | Lister les expéditions avec autorisation. |
| `PATCH` | `/api/shipments/{id}/status` | Changer le statut du colis. |
| `POST` | `/api/shipments/order/{orderId}/cancel` | Traiter une annulation envoyée par Orders en mode JWT. |
| `GET` | `/api/dashboard/shipping` | Consulter les compteurs sur l’application de lecture. |

Le [guide technique](shipping/README.md) présente les profils, les droits d’accès et les commandes de test. Le [code Java](shipping/src/main/java/eco/tp1/shipping), les [schémas PostgreSQL](shipping/src/main/resources), les [tests](shipping/src/test/java/eco/tp1/shipping) et les [manifestes Kubernetes](shipping/k8s) se trouvent dans ce dépôt.
