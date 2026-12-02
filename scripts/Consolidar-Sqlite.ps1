# Ejecutar con Backend y Razor Pages detenidos, desde cualquier carpeta.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Split-Path -Parent $PSScriptRoot
$source = Join-Path $repo 'App_Data'
$legacy = Join-Path $repo 'server/App_Data'
$target = Join-Path $repo 'Backend/App_Data'
$dbName = 'react-demo.db'
$sourceDb = Join-Path $source $dbName
$legacyDb = Join-Path $legacy $dbName
$targetDb = Join-Path $target $dbName
$settingsPath = Join-Path $repo 'Backend/appsettings.json'
$settings = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
if (-not $settings.ConnectionStrings.DemoConnection) { throw 'No se encontro DemoConnection en Backend/appsettings.json.' }
if (-not (Test-Path -LiteralPath $sourceDb)) {
    if ((Test-Path -LiteralPath $targetDb) -and -not (Test-Path -LiteralPath $legacyDb)) {
        Write-Output 'El traslado ya esta completado. No se modifico ningun archivo.'
        exit 0
    }
    throw 'No existe App_Data/react-demo.db en la raiz. No se creo ni elimino ninguna base.'
}
foreach ($suffix in @('', '-wal', '-shm', '-journal')) {
    if (Test-Path -LiteralPath ($targetDb + $suffix)) { throw 'Backend/App_Data ya contiene una base o auxiliares SQLite. No se sobrescribio nada.' }
}
# Evita trabajar mientras las aplicaciones del proyecto estan en ejecucion en Windows.
if ($env:OS -eq 'Windows_NT') {
    $running = @(Get-CimInstance Win32_Process | Where-Object {
        $_.Name -match '^ControlGastos\.(Api|Razor\.Web)\.exe$' -or
        ($_.Name -eq 'dotnet.exe' -and $_.CommandLine -match 'ControlGastos\.(Api|Razor\.Web)\.(dll|csproj)')
    })
    if ($running.Count -gt 0) { throw 'Deten Backend y Razor Pages (Shift+F5 y Ctrl+C) antes de ejecutar el traslado.' }
}
# Mantiene todas las claves existentes y solo agrega las de la carpeta elegida.
$sourceKeys = Join-Path $source 'keys'
$targetKeys = Join-Path $target 'keys'
if (Test-Path -LiteralPath $sourceKeys) {
    foreach ($file in Get-ChildItem -LiteralPath $sourceKeys -File -Recurse) {
        $relative = $file.FullName.Substring($sourceKeys.Length).TrimStart([char[]]'\/')
        $dest = Join-Path $targetKeys $relative
        if ((Test-Path -LiteralPath $dest) -and (Get-FileHash -LiteralPath $dest).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
            throw "Hay claves distintas con el mismo nombre: $relative. No se sobrescribio nada."
        }
    }
}
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$locks = @{}
$hashes = @{}
$backupDirectory = Join-Path $repo 'local-backups'
$stamp = [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)
$backupPath = Join-Path $backupDirectory ("sqlite-antes-del-traslado-$stamp.zip")
function Hash-Stream($stream) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($stream)) } finally { $sha.Dispose() }
}
try {
    # En Windows, estos permisos impiden nuevas escrituras mientras se respalda y traslada.
    foreach ($folder in @($source, $legacy, $target)) {
        foreach ($suffix in @('', '-wal', '-shm', '-journal')) {
            $path = Join-Path $folder ($dbName + $suffix)
            if (Test-Path -LiteralPath $path) {
                $locks[$path] = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::Read -bor [IO.FileShare]::Delete))
            }
        }
    }
    New-Item -ItemType Directory -Path $backupDirectory -Force | Out-Null
    $zip = [IO.Compression.ZipFile]::Open($backupPath, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($folder in @($source, $legacy, $target)) {
            if (-not (Test-Path -LiteralPath $folder)) { continue }
            foreach ($file in Get-ChildItem -LiteralPath $folder -File -Recurse -Force) {
                $name = $file.FullName.Substring($repo.Length).TrimStart([char[]]'\/').Replace([IO.Path]::DirectorySeparatorChar, [char]'/')
                $owned = -not $locks.ContainsKey($file.FullName)
                if ($owned) { $inputStream = [IO.File]::OpenRead($file.FullName) } else { $inputStream = $locks[$file.FullName] }
                try {
                    $inputStream.Position = 0
                    $entry = $zip.CreateEntry($name, [IO.Compression.CompressionLevel]::Optimal)
                    $entryStream = $entry.Open()
                    try { $inputStream.CopyTo($entryStream) } finally { $entryStream.Dispose() }
                    $inputStream.Position = 0
                    $hashes[$name] = Hash-Stream $inputStream
                } finally { if ($owned) { $inputStream.Dispose() } }
            }
        }
    } finally { $zip.Dispose() }
    # Verifica el contenido completo del ZIP antes de copiar o retirar bases.
    $zip = [IO.Compression.ZipFile]::OpenRead($backupPath)
    try {
        if ($zip.Entries.Count -ne $hashes.Count) { throw 'El respaldo tiene un numero inesperado de archivos.' }
        foreach ($entry in $zip.Entries) {
            $stream = $entry.Open()
            try { if ((Hash-Stream $stream) -ne $hashes[$entry.FullName]) { throw 'El respaldo no coincide con los archivos originales.' } }
            finally { $stream.Dispose() }
        }
    } finally { $zip.Dispose() }
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    if (Test-Path -LiteralPath $sourceKeys) {
        foreach ($file in Get-ChildItem -LiteralPath $sourceKeys -File -Recurse) {
            $relative = $file.FullName.Substring($sourceKeys.Length).TrimStart([char[]]'\/')
            $dest = Join-Path $targetKeys $relative
            if (-not (Test-Path -LiteralPath $dest)) {
                New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
                Copy-Item -LiteralPath $file.FullName -Destination $dest
            }
        }
    }
    foreach ($suffix in @('', '-wal', '-shm', '-journal')) {
        $path = $sourceDb + $suffix
        if (-not $locks.ContainsKey($path)) { continue }
        $inputStream = $locks[$path]; $inputStream.Position = 0
        $outputStream = [IO.File]::Open($targetDb + $suffix, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $inputStream.CopyTo($outputStream); $outputStream.Flush() } finally { $outputStream.Dispose() }
        if ((Get-FileHash -LiteralPath ($targetDb + $suffix)).Hash -ne (Get-FileHash -LiteralPath $path).Hash) { throw 'La copia no coincide. Los originales se mantienen.' }
    }
    $settings.ConnectionStrings.DemoConnection = 'Data Source=App_Data/react-demo.db'
    [IO.File]::WriteAllText($settingsPath, ($settings | ConvertTo-Json -Depth 100), (New-Object System.Text.UTF8Encoding($false)))
    # Solo retira las dos bases autorizadas, despues del respaldo y la verificacion.
    foreach ($base in @($sourceDb, $legacyDb)) {
        foreach ($suffix in @('', '-wal', '-shm', '-journal')) {
            if (Test-Path -LiteralPath ($base + $suffix)) { Remove-Item -LiteralPath ($base + $suffix) -Force }
        }
    }
    Write-Output "Base seleccionada: $targetDb"
    Write-Output "Respaldo verificado de ambas carpetas: $backupPath"
    Write-Output 'Conserva el ZIP fuera del repositorio si quieres una copia adicional. No se combinaron las dos bases.'
    Write-Output 'Si configuraste ConnectionStrings__DemoConnection en una terminal, elimina esa variable antes de iniciar el backend.'
} finally {
    foreach ($stream in $locks.Values) { $stream.Dispose() }
}
