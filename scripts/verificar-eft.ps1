#requires -Version 7
[CmdletBinding()]
param(
    [uri]$BaseUrl = 'http://127.0.0.1:8080',
    [string]$Evidencia = (Join-Path (Split-Path -Parent $PSScriptRoot) 'evidencia/eft-crud.json')
)

$ErrorActionPreference = 'Stop'
$base = $BaseUrl.AbsoluteUri.TrimEnd('/')
$claveOperario = $env:DEMO_OPERARIO_PASSWORD
$claveComercio = $env:DEMO_COMERCIO_PASSWORD
if ($BaseUrl.IsLoopback) {
    if (!$claveOperario) { $claveOperario = 'Operario123' }
    if (!$claveComercio) { $claveComercio = 'Comercio123' }
} elseif ($BaseUrl.Scheme -ne 'https') {
    throw 'Usa HTTPS fuera de localhost.'
}
if (!$claveOperario -or !$claveComercio) {
    throw 'Define DEMO_OPERARIO_PASSWORD y DEMO_COMERCIO_PASSWORD.'
}

$resultados = [System.Collections.Generic.List[object]]::new()
function Invocar {
    param([string]$Metodo, [string]$Ruta, [int]$Esperado, [string]$Caso,
          [hashtable]$Headers = @{}, [hashtable]$Datos)
    $parametros = @{
        Method = $Metodo
        Uri = "$base$Ruta"
        Headers = $Headers
        SkipHttpErrorCheck = $true
        StatusCodeVariable = 'codigo'
        TimeoutSec = 20
    }
    if ($null -ne $Datos) {
        $parametros.ContentType = 'application/json; charset=utf-8'
        $parametros.Body = ConvertTo-Json -InputObject $Datos -Compress
    }
    $respuesta = Invoke-RestMethod @parametros
    if ($codigo -ne $Esperado) {
        throw "$Caso devolvió HTTP $codigo y se esperaba HTTP $Esperado."
    }
    $resultados.Add([ordered]@{ caso = $Caso; metodo = $Metodo; ruta = $Ruta; http = $codigo })
    Write-Host ("{0,3}  {1,-6} {2,-29} {3}" -f $codigo, $Metodo, $Ruta, $Caso)
    $respuesta
}

$null = Invocar GET '/api/productos' 401 'Rechazo sin autenticación'
$operario = Invocar POST '/api/auth/login' 200 'Autenticación de operario' -Datos @{
    email = 'operario@bodeganube.cl'; password = $claveOperario
}
$comercio = Invocar POST '/api/auth/login' 200 'Autenticación de comercio' -Datos @{
    email = 'tienda@demo.cl'; password = $claveComercio
}
$headers = @{ Authorization = "Bearer $($operario.accessToken)" }
$headersComercio = @{ Authorization = "Bearer $($comercio.accessToken)" }
$sku = "EFT-$([guid]::NewGuid().ToString('N'))"
$alta = @{ sku = $sku; nombre = 'Producto de prueba EFT'; descripcion = 'Alta'; stockInicial = 3 }
$null = Invocar POST '/api/productos' 403 'Comercio sin permiso de escritura' $headersComercio $alta
$null = Invocar POST '/api/productos' 400 'Cuerpo con campos inválidos' $headers @{
    sku = $sku; nombre = ''; stockInicial = -1
}

$creado = Invocar POST '/api/productos' 201 'Crear producto' $headers $alta
$ruta = "/api/productos/$($creado.id)"
$eliminado = $false
try {
    $leido = Invocar GET $ruta 200 'Leer producto en solicitud independiente' $headersComercio
    if ($leido.sku -ne $sku -or $leido.stockDisponible -ne 3) { throw 'El alta registrada no coincide.' }
    $null = Invocar POST '/api/productos' 409 'Rechazo por SKU duplicado' $headers $alta
    $null = Invocar PUT $ruta 200 'Actualizar producto' $headers @{
        nombre = 'Producto EFT actualizado'; descripcion = 'Cambio persistido'
    }
    $actualizado = Invocar GET $ruta 200 'Comprobar el cambio en otra solicitud' $headers
    if ($actualizado.nombre -ne 'Producto EFT actualizado' -or
        $actualizado.descripcion -ne 'Cambio persistido' -or
        $actualizado.sku -ne $sku -or $actualizado.stockDisponible -ne 3) {
        throw 'La actualización no conservó los datos esperados.'
    }
    $null = Invocar DELETE $ruta 204 'Eliminar el producto' $headers
    $eliminado = $true
    $null = Invocar GET $ruta 404 'Confirmar que la baja se aplicó' $headers
} finally {
    if (!$eliminado) {
        try { $null = Invocar DELETE $ruta 204 'Limpieza del dato temporal' $headers }
        catch { Write-Warning "El producto de prueba $sku quedó pendiente de limpiar." }
    }
}

$null = Invocar GET '/api/ordenes' 200 'Consulta de Órdenes' $headers
$null = Invocar GET '/api/despachos' 200 'Consulta de Picking' $headers
$registro = [ordered]@{
    fechaUtc = [DateTime]::UtcNow.ToString('o')
    baseUrl = $base
    producto = @{ id = $creado.id; sku = $sku }
    resultado = 'OK'
    casos = $resultados.ToArray()
}
$destino = [IO.Path]::GetFullPath($Evidencia)
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $destino) -Force
$registro | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $destino -Encoding utf8
Write-Host "EFT CRUD OK - $($resultados.Count) comprobaciones - $destino"
