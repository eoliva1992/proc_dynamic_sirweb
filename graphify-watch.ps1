# graphify-watch.ps1
# Inicia el watcher de graphify en background.
# Ejecutar desde la raiz del proyecto: .\graphify-watch.ps1
#
# Comportamiento:
#   - Cambios en .dart/.cpp/.h/etc → rebuild automatico de graph.json (sin LLM, sin costo)
#   - Cambios en .md/.yaml/docs     → notifica que se debe correr `graphify update .`

$ErrorActionPreference = 'Stop'
Set-Location -Path $PSScriptRoot

$venvPython = Join-Path $PSScriptRoot '.graphify-venv\Scripts\python.exe'
$pythonFile = Join-Path $PSScriptRoot 'graphify-out\.graphify_python'

$PYTHON = $null
if (Test-Path $venvPython) {
    $PYTHON = $venvPython
} elseif (Test-Path $pythonFile) {
    $saved = (Get-Content $pythonFile -Raw).Trim()
    if ($saved -and (Test-Path $saved)) {
        $PYTHON = $saved
    }
}

if (-not $PYTHON) {
    Write-Host "Entorno de graphify no inicializado. Ejecutando .\graphify.ps1 --help para instalarlo..." -ForegroundColor Yellow
    & (Join-Path $PSScriptRoot 'graphify.ps1') --help | Out-Null
    if (Test-Path $venvPython) {
        $PYTHON = $venvPython
    } else {
        Write-Host "No se pudo inicializar el interprete de graphify." -ForegroundColor Red
        exit 1
    }
}

Write-Host "graphify watcher iniciando..." -ForegroundColor Cyan
Write-Host "Monitoreando: $PWD" -ForegroundColor Gray
Write-Host "Presiona Ctrl+C para detener." -ForegroundColor Gray
Write-Host ""

& $PYTHON -m graphify.watch . --debounce 3
