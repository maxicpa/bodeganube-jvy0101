#requires -Version 7.4
[CmdletBinding()]
param(
    [ValidateRange(1024, 65535)][int]$Puerto = 8085,
    [ValidateRange(2, 20)][int]$CargaEscalada = 12
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$raiz = Split-Path -Parent $PSScriptRoot
$id = [guid]::NewGuid().ToString('N').Substring(0, 8)
$stack = "ie15-$id"
$proyectoBuild = 'bodeganube-eft-swarm'
$salida = Join-Path $raiz "evidencia/swarm-$id"
$base = "http://127.0.0.1:$Puerto"
$entorno = @{
    IMAGE_REPO = 'bodeganube-ie15'
    IMAGE_TAG = $id
    GATEWAY_PORT = "$Puerto"
}

foreach ($clave in 'DB_PASSWORD', 'JWT_SECRET', 'INTERNAL_KEY', 'WEBHOOK_TOKEN', 'DEMO_OPERARIO_PASSWORD', 'DEMO_COMERCIO_PASSWORD') {
    $entorno[$clave] = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(24))
}

function Esperar-Servicios {
    for ($intento = 0; $intento -lt 75; $intento++) {
        try {
            $body = @{ email = 'operario@bodeganube.cl'; password = $entorno.DEMO_OPERARIO_PASSWORD } | ConvertTo-Json
            $login = Invoke-RestMethod -Uri "$base/api/auth/login" -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 4
            $headers = @{ Authorization = "Bearer $($login.accessToken)" }
            foreach ($ruta in 'productos', 'ordenes', 'despachos') {
                $null = Invoke-RestMethod -Uri "$base/api/$ruta" -Headers $headers -TimeoutSec 4
            }
            return
        } catch {
            Start-Sleep -Seconds 3
        }
    }
    throw 'Los servicios de Swarm no respondieron antes del límite.'
}

$previo = @{}
$stackCreado = $false
$etiquetaNuestra = $false
$swarmNuestro = $false
Push-Location $raiz
try {
    $estado = docker info --format '{{.Swarm.LocalNodeState}}'
    if ($estado -eq 'inactive') {
        Write-Host 'Inicializando Swarm local de un nodo.'
        docker swarm init | Out-Null
        $swarmNuestro = $true
    }
    $nodos = @(docker node ls -q)
    if ($nodos.Count -ne 1) {
        throw 'Este ensayo usa imágenes locales y requiere un Swarm de un solo nodo.'
    }
    $nodoLocal = docker info --format '{{.Swarm.NodeID}}'
    $label = docker node inspect $nodoLocal --format '{{ index .Spec.Labels "bodeganube_db" }}'
    if (!$label -or $label -eq '<no value>') {
        docker node update --label-add bodeganube_db=true $nodoLocal | Out-Null
        $etiquetaNuestra = $true
    } elseif ($label -ne 'true') {
        throw 'La etiqueta bodeganube_db del nodo tiene otro valor.'
    }

    foreach ($clave in $entorno.Keys) {
        $previo[$clave] = [Environment]::GetEnvironmentVariable($clave)
        [Environment]::SetEnvironmentVariable($clave, $entorno[$clave])
    }

    docker compose -p $proyectoBuild build auth-service inventario-service ordenes-service picking-service gateway
    docker compose -p $proyectoBuild pull postgres cola
    foreach ($svc in 'auth-service', 'inventario-service', 'ordenes-service', 'picking-service', 'gateway') {
        docker tag "$proyectoBuild-$($svc):latest" "$($env:IMAGE_REPO)/$($svc):$env:IMAGE_TAG"
    }

    $null = New-Item -ItemType Directory -Force -Path $salida
    $stackCreado = $true
    docker stack deploy --resolve-image never -c docker-stack.yml -c docker-stack.local.yml $stack
    Esperar-Servicios
    docker stack services $stack | Tee-Object -FilePath (Join-Path $salida 'replicas-base.txt')
    & (Join-Path $PSScriptRoot 'prueba-10.ps1') -BaseUrl $base -Carga 6 -Evidencia (Join-Path $salida 'base.json')

    docker service scale --detach=false "$($stack)_ordenes-service=2" "$($stack)_worker=2"
    $iniciadas = $false
    for ($intento = 0; $intento -lt 40; $intento++) {
        $logs = @(docker service logs "$($stack)_ordenes-service" 2>&1)
        if (@($logs | Select-String 'Started OrdenesServiceApplication').Count -ge 2) {
            $iniciadas = $true
            break
        }
        Start-Sleep -Seconds 2
    }
    if (!$iniciadas) { throw 'Las dos réplicas de Órdenes no alcanzaron estado disponible.' }
    docker stack services $stack | Tee-Object -FilePath (Join-Path $salida 'replicas-escaladas.txt')
    & (Join-Path $PSScriptRoot 'prueba-10.ps1') -BaseUrl $base -Carga $CargaEscalada -Evidencia (Join-Path $salida 'escalada.json')

    docker service logs "$($stack)_gateway" 2>&1 | Select-String '"paso": "encolado"' | ForEach-Object { $_.Line } | Set-Content (Join-Path $salida 'publicacion.txt')
    docker service logs "$($stack)_worker" 2>&1 | Select-String '"paso": "consumido"' | ForEach-Object { $_.Line } | Set-Content (Join-Path $salida 'consumo.txt')
} finally {
    try {
        if ($stackCreado) {
            docker stack rm --detach=false $stack | Out-Null
            $volumen = "${stack}_bodeganube-data"
            if (docker volume ls --format '{{.Name}}' | Where-Object { $_ -eq $volumen }) {
                $PSNativeCommandUseErrorActionPreference = $false
                for ($intento = 0; $intento -lt 30; $intento++) {
                    $resultado = docker volume rm $volumen 2>&1
                    if ($LASTEXITCODE -eq 0) { break }
                    Start-Sleep -Seconds 1
                }
                if ($LASTEXITCODE -ne 0) {
                    Write-Warning "Docker conservó el volumen temporal ${volumen}. $resultado"
                }
                $PSNativeCommandUseErrorActionPreference = $true
            }
        }
        if ($etiquetaNuestra) { docker node update --label-rm bodeganube_db $nodoLocal | Out-Null }
        if ($swarmNuestro -and @(docker node ls -q).Count -eq 1 -and @(docker service ls -q).Count -eq 0) {
            docker swarm leave --force | Out-Null
        }
    } finally {
        foreach ($clave in $previo.Keys) {
            [Environment]::SetEnvironmentVariable($clave, $previo[$clave])
        }
        Pop-Location
    }
}
Write-Host "SWARM OK - $salida"
