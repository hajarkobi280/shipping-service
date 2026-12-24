param(
    [string]$GatewayUrl = 'http://localhost:8180',
    [string]$RabbitUrl = 'http://localhost:15672',
    [string]$RabbitUser = 'lab',
    [string]$RabbitPassword = $env:LAB_RABBIT_PASSWORD,
    [string]$KafkaContainer = 'msoa-lab-kafka-1',
    [switch]$TestRestart
)

$ErrorActionPreference = 'Stop'
$compose = Join-Path $PSScriptRoot '..\compose.yaml'
if (-not $RabbitPassword) {
    $settings = & docker compose -f $compose config --format json | ConvertFrom-Json
    $RabbitPassword = $settings.services.shipping.environment.SPRING_RABBITMQ_PASSWORD
    if (-not $RabbitPassword) { throw 'Configure LAB_RABBIT_PASSWORD in .env or the environment.' }
}
$id = 'shipping-check-' + [guid]::NewGuid().ToString('N')
$message = @{
    messageId = [guid]::NewGuid().ToString()
    type = 'ShipmentRequested'
    orderId = $id
    address = '10 rue Test, Casablanca'
    customer = @{ name = 'Shipping integration test'; address = '10 rue Test'; city = 'Casablanca' }
}
$basic = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${RabbitUser}:${RabbitPassword}"))
$headers = @{ Authorization = "Basic $basic" }

function Publish-Request {
    $payload = @{
        properties = @{ delivery_mode = 2; content_type = 'application/json' }
        routing_key = 'shipping_requests'
        payload = ($message | ConvertTo-Json -Depth 5 -Compress)
        payload_encoding = 'string'
    } | ConvertTo-Json -Depth 6 -Compress
    $result = Invoke-RestMethod -Method Post -Uri "$RabbitUrl/api/exchanges/%2F/amq.default/publish" `
        -Headers $headers -ContentType 'application/json' -Body $payload -TimeoutSec 10
    if (-not $result.routed) { throw 'RabbitMQ did not route the message to shipping_requests.' }
}

function Wait-Shipment {
    for ($attempt = 0; $attempt -lt 45; $attempt++) {
        try {
            return Invoke-RestMethod "$GatewayUrl/api/shipments/order/$id" -TimeoutSec 5
        } catch {
            if ($attempt -eq 44) { throw }
            Start-Sleep -Seconds 1
        }
    }
}

# Test data is retained deliberately: the corresponding Kafka history cannot be erased safely.
# This script never reads or writes another service's database.
$stopped = $false
try {
    if ($TestRestart) {
        & docker compose -f $compose stop shipping
        if ($LASTEXITCODE -ne 0) { throw 'Cannot stop Shipping.' }
        $stopped = $true
    }
    Publish-Request
    Publish-Request
} finally {
    if ($stopped) {
        & docker compose -f $compose start shipping
        if ($LASTEXITCODE -ne 0) { throw 'Cannot restart Shipping; run docker compose start shipping.' }
    }
}

$shipment = Wait-Shipment
if ($shipment.status -ne 'PREPARING') { throw "Unexpected status: $($shipment.status)" }
if ($shipment.address.city -ne 'Casablanca') { throw 'Shipping address was not preserved.' }

$existing = Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$GatewayUrl/api/shipments" `
    -ContentType 'application/json' -Body (@{ orderId = $id; address = $message.customer } | ConvertTo-Json) -TimeoutSec 10
if ($existing.StatusCode -ne 200 -or ($existing.Content | ConvertFrom-Json).id -ne $shipment.id) {
    throw 'Idempotent POST must return 200 with the existing shipment.'
}

$cancelled = Invoke-RestMethod -Method Patch -Uri "$GatewayUrl/api/shipments/$($shipment.id)/status" `
    -ContentType 'application/json' -Body '{"status":"CANCELLED"}' -TimeoutSec 10
if ($cancelled.status -ne 'CANCELLED') { throw 'Cancellation failed.' }

# Kafka's console consumer returns a nonzero code on the expected idle timeout;
# inspect the collected events to distinguish a complete scenario from a broker failure.
$kafkaLog = Join-Path ([IO.Path]::GetTempPath()) ("shipping-kafka-" + [guid]::NewGuid().ToString('N') + '.log')
try {
    $verified = $false
    for ($attempt = 0; $attempt -lt 3 -and -not $verified; $attempt++) {
        $savedPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            # The lab contract uses one partition. Direct assignment avoids consumer-group startup delays.
            $records = & docker exec $KafkaContainer /opt/kafka/bin/kafka-console-consumer.sh `
                --bootstrap-server kafka:29092 --topic shipments --partition 0 --offset earliest --timeout-ms 20000 2> $kafkaLog
        } finally { $ErrorActionPreference = $savedPreference }
        $events = @($records | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json } |
            Where-Object { $_.orderId -eq $id })
        $unique = @($events | Sort-Object -Property eventId -Unique)
        $verified = $unique.Count -eq 2 -and $events[0].type -eq 'ShipmentCreated' -and
            $events[-1].type -eq 'ShipmentStatusChanged' -and $events[-1].status -eq 'CANCELLED'
    }
    if (-not $verified) {
        Get-Content -LiteralPath $kafkaLog -Tail 5 | Write-Warning
        throw "Expected ShipmentCreated then ShipmentStatusChanged(CANCELLED) on Kafka for $id; found $($unique.Count) unique events."
    }
} finally {
    if (Test-Path -LiteralPath $kafkaLog) { Remove-Item -LiteralPath $kafkaLog }
}

Write-Host "OK | RabbitMQ -> Shipping -> Gateway -> Kafka | duplicate delivery + idempotent REST + cancellation | $id"
Write-Host "Test shipment retained: $($shipment.id) (CANCELLED)."
