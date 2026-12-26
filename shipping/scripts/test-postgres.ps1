$ErrorActionPreference = 'Stop'
$module = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$compose = Join-Path $module 'compose.verify.yaml'
$port = if ($env:SHIPPING_TEST_DB_PORT) { $env:SHIPPING_TEST_DB_PORT } else { '15436' }
Push-Location $module
try {
    docker compose -f $compose up -d --wait --wait-timeout 180
    if ($LASTEXITCODE -ne 0) { throw 'PostgreSQL did not become healthy.' }
    & .\mvnw.cmd -B -ntp verify `
        "-Dspring.datasource.url=jdbc:postgresql://127.0.0.1:${port}/shipping_test" `
        '-Dspring.datasource.driver-class-name=org.postgresql.Driver' `
        '-Dspring.datasource.username=shipping_test' '-Dspring.datasource.password=shipping-test-only'
    if ($LASTEXITCODE -ne 0) { throw 'PostgreSQL verification failed.' }
} finally {
    docker compose -f $compose down
    Pop-Location
}
