# graphify.ps1
# Lanzador de graphify para este proyecto.
#
# El ejecutable `graphify` no esta en el PATH: graphify vive dentro del
# interprete de Python cuya ruta quedo guardada en graphify-out\.graphify_python
# durante la instalacion. Este script lo lee y delega todos los argumentos.
#
# Uso (desde la raiz del proyecto):
#   .\graphify.ps1 update .                 -> reindexa el codigo (sin LLM, sin costo)
#   .\graphify.ps1 query "como funciona X"  -> pregunta al grafo
#   .\graphify.ps1 path "A" "B"             -> camino mas corto entre dos nodos
#   .\graphify.ps1 explain "guardRequest"   -> explicacion de un nodo
#   .\graphify.ps1 god-nodes --top 10       -> hubs del proyecto
#   .\graphify.ps1 --help                   -> todos los comandos

param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Args
)

$ErrorActionPreference = 'Stop'
Set-Location -Path $PSScriptRoot

$venvDir = Join-Path $PSScriptRoot '.graphify-venv'
$venvPython = Join-Path $venvDir 'Scripts\python.exe'
$outDir = Join-Path $PSScriptRoot 'graphify-out'
$pythonFile = Join-Path $outDir '.graphify_python'

function Resolve-GraphifyPython {
    if (Test-Path $venvPython) {
        return $venvPython
    }
    if (Test-Path $pythonFile) {
        $saved = (Get-Content $pythonFile -Raw).Trim()
        if ($saved -and (Test-Path $saved)) {
            return $saved
        }
    }
    return $null
}

$python = Resolve-GraphifyPython

if (-not $python) {
    Write-Host "Inicializando entorno local de graphify en .graphify-venv ..." -ForegroundColor Cyan
    $basePython = Get-Command python -ErrorAction SilentlyContinue
    $pyLauncher = Get-Command py -ErrorAction SilentlyContinue

    if ($basePython) {
        & $basePython.Source -m venv $venvDir
    } elseif ($pyLauncher) {
        & $pyLauncher.Source -3 -m venv $venvDir
    } else {
        Write-Host "No se encontro Python en el PATH. Instala Python 3.10+ y vuelve a ejecutar .\graphify.ps1 update ." -ForegroundColor Red
        exit 1
    }

    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $venvPython)) {
        Write-Host "No se pudo crear el entorno virtual en .graphify-venv." -ForegroundColor Red
        exit 1
    }

    Write-Host "Instalando graphifyy en .graphify-venv ..." -ForegroundColor Cyan
    & $venvPython -m pip install --upgrade pip graphifyy
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Error instalando graphifyy." -ForegroundColor Red
        exit 1
    }

    $python = $venvPython
}

if (-not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null
}
$currentSaved = if (Test-Path $pythonFile) { (Get-Content $pythonFile -Raw).Trim() } else { '' }
if ($currentSaved -ne $python) {
    Set-Content -Path $pythonFile -Value $python -NoNewline
}

if (-not $Args -or $Args.Count -eq 0) {
    $Args = @('--help')
}

& $python -m graphify @Args
exit $LASTEXITCODE

