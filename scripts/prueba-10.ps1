#requires -Version 7
[CmdletBinding()]
param(
    [uri]$BaseUrl = 'http://127.0.0.1:8080',
    [string]$WebhookToken = $env:WEBHOOK_TOKEN,
    [string]$ClaveOperario = $env:DEMO_OPERARIO_PASSWORD,
    [string]$ClaveComercio = $env:DEMO_COMERCIO_PASSWORD,
    [ValidateRange(2, 20)][int]$Carga = 6,
    [ValidateRange(15, 600)][int]$EsperaSegundos = 120,
    [string]$Evidencia
)

$ErrorActionPreference = 'Stop'
$base = $BaseUrl.AbsoluteUri.TrimEnd('/')
if ($BaseUrl.Host -in @('127.0.0.1', 'localhost', '::1')) {
    if (!$WebhookToken) { $WebhookToken = 'webhook-dev-token' }
    if (!$ClaveOperario) { $ClaveOperario = 'Operario123' }
    if (!$ClaveComercio) { $ClaveComercio = 'Comercio123' }
} elseif ($BaseUrl.Scheme -ne 'https') {
    throw 'Usa HTTPS con el gateway desplegado.'
}
if (!$WebhookToken -or !$ClaveOperario -or !$ClaveComercio) {
    throw 'Define WEBHOOK_TOKEN, DEMO_OPERARIO_PASSWORD y DEMO_COMERCIO_PASSWORD.'
}

function Api {
    param([string]$Metodo, [string]$Ruta, [int]$Esperado, [hashtable]$Headers = @{}, $Datos)
    $argumentos = @{
        Uri = "$base$Ruta"
        Method = $Metodo
        Headers = $Headers
        SkipHttpErrorCheck = $true
        StatusCodeVariable = 'codigo'
        TimeoutSec = 20
    }
    if ($null -ne $Datos) {
        $argumentos.ContentType = 'application/json; charset=utf-8'
        $argumentos.Body = ConvertTo-Json -InputObject $Datos -Depth 8 -Compress
    }
    $respuesta = Invoke-RestMethod @argumentos
    if ($codigo -ne $Esperado) {
        throw "$Metodo $Ruta devolvió HTTP $codigo y se esperaba HTTP $Esperado. $($respuesta | ConvertTo-Json -Depth 5 -Compress)"
    }
    return $respuesta
}

function Verificar([bool]$Condicion, [string]$Detalle) {
    if (!$Condicion) { throw $Detalle }
}

function Venta([string]$Id, [int]$Cantidad = 1) {
    @{
        externalId = $Id
        comercioId = $comercio.comercioId
        cliente = 'Prueba EP3'
        items = @(@{ sku = $sku; cantidad = $Cantidad })
    }
}

function Esperar-Ordenes([string[]]$Ids, [string]$Estado) {
    $reloj = [Diagnostics.Stopwatch]::StartNew()
    do {
        $ordenes = @(Api GET '/api/ordenes' 200 $operario)
        $encontradas = @($ordenes | Where-Object { $_.externalId -in $Ids })
        if (@($encontradas | Where-Object estado -EQ $Estado).Count -eq $Ids.Count) {
            return $encontradas
        }
        Start-Sleep -Milliseconds 750
    } while ($reloj.Elapsed.TotalSeconds -lt $EsperaSegundos)
    throw "Tiempo de espera agotado para $Estado. Órdenes encontradas: $($encontradas | ConvertTo-Json -Depth 4 -Compress)"
}

function Despachar($Orden) {
    $picking = Api POST '/api/despachos' 201 $operario @{ ordenId = $Orden.id }
    Verificar ($picking.estado -eq 'EN_PICKING') "Picking inesperado para orden $($Orden.id)."
    $envio = Api POST "/api/despachos/$($picking.id)/despachar" 200 $operario @{ transportista = 'Demo EP3' }
    $final = Api GET "/api/ordenes/$($Orden.id)" 200 $comercioHeaders
    Verificar ($envio.estado -eq 'DESPACHADO' -and $final.estado -eq 'DESPACHADA' -and
        $envio.trackingNumber -and $final.trackingNumber -eq $envio.trackingNumber) "Despacho inconsistente de orden $($Orden.id)."
    $final
}

$relojTotal = [Diagnostics.Stopwatch]::StartNew()
$id = [guid]::NewGuid().ToString('N').Substring(0, 12)
$sku = "EP3-$id"
$primera = "$id-simple"
$stockInicial = $Carga + 2
$webhookHeaders = @{ 'X-Webhook-Token' = $WebhookToken }

Write-Host '[1/5] Autenticación y protección del gateway'
$null = Api GET '/api/ordenes' 401
$null = Api GET '/internal/ordenes/1' 404
$oper = Api POST '/api/auth/login' 200 @{} @{ email = 'operario@bodeganube.cl'; password = $ClaveOperario }
$comercio = Api POST '/api/auth/login' 200 @{} @{ email = 'tienda@demo.cl'; password = $ClaveComercio }
$operario = @{ Authorization = "Bearer $($oper.accessToken)" }
$comercioHeaders = @{ Authorization = "Bearer $($comercio.accessToken)" }
$producto = Api POST '/api/productos' 201 $operario @{ sku = $sku; nombre = 'Producto prueba EP3'; stockInicial = $stockInicial }
$null = Api POST '/api/webhooks/ventas' 401 @{} (Venta $primera)
$null = Api POST '/api/webhooks/ventas' 400 $webhookHeaders @{ externalId = 'cuerpo-incompleto' }

Write-Host '[2/5] Venta, cola, reserva y despacho'
$inicio = [Diagnostics.Stopwatch]::StartNew()
$ack = Api POST '/api/webhooks/ventas' 202 $webhookHeaders (Venta $primera)
Verificar ($ack.estado -eq 'ENCOLADO' -and $ack.messageId -and $ack.externalId -eq $primera) 'Falta confirmación de publicación.'
$orden = Esperar-Ordenes @($primera) 'DISPONIBLE_PICKING'
$reservado = Api GET "/api/productos/$($producto.id)" 200 $operario
Verificar ($reservado.stockDisponible -eq ($stockInicial - 1) -and $reservado.stockReservado -eq 1) 'Reserva inicial incorrecta.'
$resultado = Despachar $orden
$inicio.Stop()
Write-Host "  HTTP 202 | mensaje $($ack.messageId) | orden $($resultado.id) | tracking $($resultado.trackingNumber)"

Write-Host "[3/5] Ráfaga de $Carga ventas en paralelo y reenvío de la primera"
$idsCarga = @(1..$Carga | ForEach-Object { "$id-carga-$_" })
$ventas = @($idsCarga | ForEach-Object { Venta $_ })
$ventas += Venta $primera
$relojCarga = [Diagnostics.Stopwatch]::StartNew()
$publicados = @($ventas | ForEach-Object -Parallel {
    $mensaje = $_
    $endpoint = $using:base
    $respuesta = Invoke-RestMethod -Method Post -Uri "$endpoint/api/webhooks/ventas" -Headers $using:webhookHeaders -ContentType 'application/json; charset=utf-8' -Body (ConvertTo-Json -InputObject $mensaje -Depth 8 -Compress) -SkipHttpErrorCheck -StatusCodeVariable codigo -TimeoutSec 20
    [pscustomobject]@{ codigo = $codigo; estado = $respuesta.estado; externalId = $mensaje.externalId; messageId = $respuesta.messageId }
} -ThrottleLimit 5)
Verificar ($publicados.Count -eq ($Carga + 1)) 'Faltan respuestas de la ráfaga.'
Verificar (@($publicados | Where-Object { $_.codigo -ne 202 -or $_.estado -ne 'ENCOLADO' -or !$_.messageId }).Count -eq 0) 'Algún mensaje no quedó encolado.'
$lote = @(Esperar-Ordenes $idsCarga 'DISPONIBLE_PICKING')
$relojCarga.Stop()
$despachadas = @($lote | ForEach-Object { Despachar $_ })
Verificar (@($despachadas.trackingNumber | Sort-Object -Unique).Count -eq $Carga) 'Hay números de seguimiento repetidos.'
Write-Host "  $Carga órdenes reservadas en $($relojCarga.ElapsedMilliseconds) ms y luego despachadas."

Write-Host '[4/5] Venta sin stock e idempotencia'
$idSinStock = "$id-sin-stock"
$ackSinStock = Api POST '/api/webhooks/ventas' 202 $webhookHeaders (Venta $idSinStock 2)
$sinStock = Esperar-Ordenes @($idSinStock) 'SIN_STOCK'
$finalStock = Api GET "/api/productos/$($producto.id)" 200 $operario
Verificar ($finalStock.stockDisponible -eq 1 -and $finalStock.stockReservado -eq 0) 'Saldo final incorrecto.'
$todas = @(Api GET '/api/ordenes' 200 $operario)
Verificar (@($todas | Where-Object externalId -EQ $primera).Count -eq 1) 'Se duplicó la primera orden.'
$ids = @($primera) + $idsCarga + @($idSinStock)
$relojAvisos = [Diagnostics.Stopwatch]::StartNew()
do {
    $avisos = @(Api GET '/api/avisos' 200 $operario)
    $porVerificar = @($avisos | Where-Object externalId -In $ids)
    $procesados = $porVerificar.Count -eq $ids.Count -and @($porVerificar | Where-Object estado -NE 'PROCESADO').Count -eq 0
    if (!$procesados) { Start-Sleep -Milliseconds 750 }
} until ($procesados -or $relojAvisos.Elapsed.TotalSeconds -ge $EsperaSegundos)
Verificar $procesados 'Faltan avisos procesados.'
Write-Host "  Orden $($sinStock.id) SIN_STOCK | saldo 1 disponible y 0 reservado"

Write-Host '[5/5] Evidencia de la ejecución'
$reporte = [ordered]@{
    prueba = 'IE15 / Prueba 10'
    resultado = 'OK'
    utc = [DateTime]::UtcNow.ToString('o')
    gateway = $base
    sku = $sku
    simple = @{ externalId = $primera; messageId = $ack.messageId; ordenId = $resultado.id; tracking = $resultado.trackingNumber; ms = $inicio.ElapsedMilliseconds }
    carga = @{ ventas = $Carga; msHastaLaReserva = $relojCarga.ElapsedMilliseconds; publicaciones = $publicados
        despachos = @($despachadas | Select-Object id, externalId, estado, trackingNumber) }
    sinStock = @{ externalId = $idSinStock; messageId = $ackSinStock.messageId; ordenId = $sinStock.id; estado = $sinStock.estado }
    stockFinal = $finalStock | Select-Object stockDisponible, stockReservado
    avisosProcesados = $porVerificar.Count
    msTotal = $relojTotal.ElapsedMilliseconds
}
if (!$Evidencia) { $Evidencia = Join-Path $PSScriptRoot "../evidencia/prueba-10-$id.json" }
$archivo = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Evidencia)
$null = New-Item -ItemType Directory -Force -Path ([IO.Path]::GetDirectoryName($archivo))
$reporte | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $archivo -Encoding utf8
Write-Host "PRUEBA 10 OK - $archivo"
