$ErrorActionPreference = 'Stop'
$module = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$compose = Join-Path $module 'compose.verify.yaml'
$port = if ($env:SHIPPING_TEST_DB_PORT) { $env:SHIPPING_TEST_DB_PORT } else { '13316' }
$testExitCode = 1
try {
    & docker compose -f $compose up -d --wait --wait-timeout 180
    if ($LASTEXITCODE -ne 0) { throw 'MySQL verification container did not become healthy.' }
    Push-Location $module
    try {
        & .\mvnw.cmd -B -ntp verify `
            "-Dspring.datasource.url=jdbc:mysql://127.0.0.1:${port}/shipping_test?allowPublicKeyRetrieval=true" `
            '-Dspring.datasource.driver-class-name=com.mysql.cj.jdbc.Driver' `
            '-Dspring.datasource.username=shipping_test' '-Dspring.datasource.password=shipping-test-only'
        $testExitCode = $LASTEXITCODE
    } finally { Pop-Location }
} finally {
    # Only the dedicated verification project is removed; the lab remains running.
    & docker compose -f $compose down
}
if ($testExitCode -ne 0) { throw "MySQL verification failed (Maven exit $testExitCode)." }
