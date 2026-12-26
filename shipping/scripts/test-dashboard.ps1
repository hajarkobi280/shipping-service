$ErrorActionPreference='Stop'
$suffix=[Guid]::NewGuid().ToString('N').Substring(0,12)
$db="shipping-read-db-$suffix"
$app="shipping-read-app-$suffix"
$env:DASHBOARD_DB_PASSWORD=[Guid]::NewGuid().ToString('N')
$env:POSTGRES_PASSWORD=$env:DASHBOARD_DB_PASSWORD
docker run --rm --name $db --network msoa-lab_default --tmpfs /var/lib/postgresql/data -e POSTGRES_DB=dashboard_db -e POSTGRES_USER=dashboard -e POSTGRES_PASSWORD -d postgres:16-alpine
if($LASTEXITCODE){throw 'Test database unavailable'}
try {
  for ($i=0;$i -lt 40;$i++){
    docker exec $db pg_isready -h 127.0.0.1 -U dashboard -d dashboard_db
    if(!$LASTEXITCODE){break}
    Start-Sleep -Seconds 2
  }
  docker run --rm --name $app --network msoa-lab_default -e SPRING_PROFILES_ACTIVE=dashboard -e SHIPPING_SECURITY_ISSUER=https://issuer.invalid -e SHIPPING_SECURITY_JWKS=https://issuer.invalid/keys -e SHIPPING_DASHBOARD_GROUP=$app -e DASHBOARD_DB_PASSWORD -e "DASHBOARD_DB_URL=jdbc:postgresql://${db}:5432/dashboard_db" --memory=448m -d hajarkobi/project-of-microservice:shipping-v2.0.0
  if($LASTEXITCODE){throw 'Test dashboard unavailable'}
  try {
    for($i=0;$i -lt 36;$i++) {
      Start-Sleep -Seconds 4
      $ready=docker exec $db psql -U dashboard -d dashboard_db -Atc "SELECT to_regclass('dashboard_shipments') IS NOT NULL"
      if ($ready -eq 't'){
        $n=docker exec $db psql -U dashboard -d dashboard_db -Atc "SELECT count(*) FROM dashboard_shipments WHERE order_id LIKE 'shipping-check-%' AND status='CANCELLED' AND version=2"
        if([int]$n -gt 0){break}
      }
    }
    if([int]$n -lt 1){
      docker logs $app --tail 60 2>&1 | Select-String 'Exception|ERROR|Caused by|Failed|Started'
      throw 'No projected cancellation'
    }
    docker exec $db psql -U dashboard -d dashboard_db -c 'SELECT status,version,count(*) FROM dashboard_shipments GROUP BY status,version'
    docker exec $db psql -U dashboard -d dashboard_db -c 'SELECT count(*) AS consumed FROM dashboard_events'
  } finally {docker stop $app}
} finally {docker stop $db}
