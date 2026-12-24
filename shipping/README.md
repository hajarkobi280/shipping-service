# Service Shipping — port 8086

Service Spring Boot 4 / Java 21, MySQL, RabbitMQ et Kafka. Référence :
`API_Contract_Microservices_v14.docx`, sections 2, 8, 10.6, 15, 16 et 20
(le titre interne du document indique encore « Version 13 »).

## API REST

| Méthode | Chemin | Résultat |
|---|---|---|
| GET | `/api/shipments` | Liste ; jeton Bearer vérifié par `GET /api/auth/me`, conformément à §8.1 |
| GET | `/api/shipments/order/{orderId}` | Expédition d'une commande ; 404 si absente |
| POST | `/api/shipments` | Commande PAID : 201 PREPARING ; expédition existante : 200, sans doublon (§15.7) |
| PATCH | `/api/shipments/{id}/status` | Transition autorisée et synchronisation Orders |

Corps de création :

```json
{"orderId":"order-id","address":{"name":"Hajar","address":"10 rue Test","city":"Casablanca"}}
```

Corps de changement de statut : `{"status":"SHIPPED"}`.

Transitions : `PREPARING → SHIPPED ou CANCELLED`, `SHIPPED → IN_TRANSIT`,
`IN_TRANSIT → DELIVERED`. DELIVERED et CANCELLED sont finaux.
SHIPPED et DELIVERED sont transmis à Orders avec l'en-tête Authorization reçu.
Le contrôle Auth concerne la liste (§8.1) ; les routes de collaboration restent
accessibles aux services du réseau de TP. Ce réseau doit rester privé.

Erreurs : `{"message":"...","status":400}`. Les champs requis ou trop longs
renvoient 400, les ressources absentes 404, les conflits métier 409,
les réponses invalides des services 502 et leur indisponibilité 503.
La liste renvoie 401 pour un jeton absent/invalide ; Auth indisponible renvoie 503.
Limites persistées : orderId/messageId 64 caractères ; nom/adresse/ville 255.
Dates ISO-8601 UTC ; numéro de suivi `MSOA-` suivi d'un UUID sans tirets.

## Fiabilité et messagerie

Le profil `lab` consomme la file durable `shipping_requests` avec acquittement manuel.
Le message, l'expédition et l'événement Kafka sont persistés dans une transaction.
Un doublon de messageId ou d'orderId ne produit pas une deuxième expédition.
Réutiliser un messageId pour une autre commande est rejeté.
Les messages invalides sont rejetés sans remise en file ; les erreurs techniques
sont remises en file. Aucun dead-letter exchange n'est configuré dans le TP.

```json
{
  "messageId":"unique-message-id",
  "type":"ShipmentRequested",
  "orderId":"paid-order-id",
  "address":"10 rue Test, Casablanca",
  "customer":{"name":"Hajar","address":"10 rue Test","city":"Casablanca"}
}
```

`messageId`, `type`, `orderId` et `address` sont obligatoires. `customer` est optionnel.
Sans customer, le nom vaut `Customer`, la dernière virgule sépare adresse et ville ;
sans virgule, la ville reste vide. Payments doit publier uniquement après confirmation
PAID par Orders ; le consommateur n'effectue pas une nouvelle lecture d'Orders.

L'outbox transactionnelle publie `ShipmentCreated` et `ShipmentStatusChanged` sur
`shipments`, clé `orderId`, avec eventId et occurredAt. Elle conserve les événements
tant que Kafka n'a pas confirmé. Une reprise peut republier un événement avec le même
eventId : Analytics doit le dédupliquer. Le topic doit être créé par l'infrastructure.

Les transitions verrouillent la ligne avant l'appel Orders : une annulation concurrente
ne peut pas écraser une expédition déjà confirmée. Un échec REST annule les écritures
locales et l'événement. REST et MySQL ne constituent toutefois pas une transaction
distribuée : si Orders valide puis que la réponse réseau ou le commit local échoue,
une réconciliation avec Orders peut être nécessaire. L'annulation d'une commande avant
l'arrivée d'un message de paiement retardé nécessite également une coordination avec
Orders/Payments ; ce contrat ne définit pas de message d'annulation RabbitMQ.

## Démarrage

Prérequis : Java 21, Docker Desktop ; infrastructure `msoa-lab` démarrée avec
Orders, RabbitMQ, Kafka (topic shipments), Gateway et, pour la liste authentifiée, Auth.
Depuis ce dossier, copier `.env.example` dans `.env` au premier lancement.
Renseigner le mot de passe de la base Shipping et celui du compte RabbitMQ du lab.
Le fichier `.env` reste local. Pour utiliser l’image publiée, lancer
`docker compose pull shipping` puis `docker compose up -d --no-build`.
Pour compiler le service depuis les sources, utiliser les commandes suivantes.

```powershell
.\mvnw.cmd verify
docker compose up -d --build
docker compose ps
Invoke-RestMethod http://localhost:8180/api/shipments/order/order-demo-001
```

Le Compose rejoint le réseau externe `msoa-lab_default`, utilise sa propre base
`shipping-db` et publie `127.0.0.1:8086`. Les autres services utilisent
`http://shipping:8086`, le navigateur `http://localhost:8180/api/shipments`.
L'image construite localement porte le tag configuré par SHIPPING_IMAGE ; aucune
publication Docker Hub n'est effectuée par `docker compose up`.

| Variable | Défaut Compose | Usage |
|---|---|---|
| SHIPPING_PORT | 8086 | Port local |
| SHIPPING_IMAGE | hajarkobi/project-of-microservice:shipping-v1.1.0 | Image locale / registre |
| LAB_DB_PASSWORD | À renseigner | Mot de passe du compte Shipping |
| ORDERS_URL | http://order:8084 | Service Orders |
| AUTH_URL | http://auth:8081 | Validation du jeton de la liste |
| KAFKA_BOOTSTRAP_SERVERS | kafka:29092 | Broker Kafka |
| RABBITMQ_HOST / RABBITMQ_PORT | rabbitmq / 5672 | Broker RabbitMQ |
| RABBITMQ_USER / LAB_RABBIT_PASSWORD | lab / à renseigner | Compte initialisé dans RabbitMQ |

Le mot de passe RabbitMQ doit correspondre au volume déjà initialisé de l'infrastructure.
Modifier une variable ne change pas un mot de passe déjà enregistré dans un volume.

Pour lancer depuis l'IDE, le profil par défaut `local` utilise MySQL sur localhost:3306
et Orders sur localhost:8084. Définir DB_URL, DB_USER et DB_PASSWORD selon sa base,
puis `.\mvnw.cmd spring-boot:run`. Ce profil est REST uniquement ; RabbitMQ et le relais
Kafka sont activés par `lab`. Pour utiliser lab depuis Windows, fournir les URL et ports
publiés dans les variables Spring correspondantes.

## Vérifications reproductibles

```powershell
# Tests HTTP, transitions, concurrence, idempotence, rollback et reprise Kafka sur H2.
.\mvnw.cmd verify

# Même suite sur MySQL 8.4 jetable ; port 13316, aucune donnée du lab modifiée.
.\scripts\test-mysql.ps1

# Gateway + RabbitMQ + Shipping ; conserve une expédition de test CANCELLED.
.\scripts\test-lab.ps1

# Même scénario, messages publiés pendant l'arrêt de Shipping, puis redémarrage.
.\scripts\test-lab.ps1 -TestRestart
```

Le script lab simule le message de Payments ; il n'effectue pas un achat réel.
Il vérifie les deux événements sur le topic shipments via le conteneur
`msoa-lab-kafka-1` (option `-KafkaContainer` pour un autre nom).
Les tests Java simulent Orders, Auth et le producteur Kafka. La suite MySQL utilise
`compose.verify.yaml`, un stockage temporaire et supprime son conteneur à la fin.
Le scénario complet d'achat reste à valider avec Auth, Catalog, Inventory, Payments
et Analytics déployés par l'équipe.

Tables : shipments, processed_messages, shipment_event_outbox (profil lab).
Le seed idempotent contient `shipment-demo-001` / `order-demo-001`, DELIVERED.
Le schéma existant est conservé : aucune migration destructive n'est nécessaire.
