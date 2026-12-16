$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
. (Join-Path $scripts 'common-windows.ps1')
. (Join-Path $scripts 'theme-windows.ps1')
$original = $env:LOCALAPPDATA
$temp = Join-Path ([IO.Path]::GetTempPath()) ('dreamskin-rotation-' + [guid]::NewGuid().ToString('N'))
function Invoke-RotationSettings([string]$Value, [switch]$ExpectFailure) {
  $arguments = if ($Value) { @('-Action', 'SaveRotation', '-Value', $Value) } else { @('-Action', 'Rotation') }
  $json = & pwsh.exe -NoLogo -NoProfile -NonInteractive -File (Join-Path $scripts 'native-manager.ps1') @arguments 2>$null
  if (($LASTEXITCODE -ne 0) -ne $ExpectFailure.IsPresent) { throw 'Unexpected rotation command result.' }
  if (-not $ExpectFailure) { $json | ConvertFrom-Json }
}
try {
  $env:LOCALAPPDATA = $temp
  $images = Join-Path $temp 'CodexDreamSkin/images'
  $null = New-Item -ItemType Directory -Path $images -Force
  Invoke-RotationSettings 'true:10' -ExpectFailure
  foreach ($name in 'one.jpg', 'two.jpg') {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../assets/dream-reference.jpg') -Destination (Join-Path $images $name)
  }
  $null = Invoke-RotationSettings 'true:10'
  $state = Get-DreamSkinRotationState
  if (-not $state.enabled -or $state.intervalSeconds -ne 10) { throw 'Tray did not see workspace settings.' }
  foreach ($name in 'one.jpg', 'two.jpg', 'one.jpg') {
    $state.lastChangeUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString('o')
    $null = Write-DreamSkinRotationState -State $state
    if (-not (Invoke-DreamSkinRotationTick)) { throw 'Due rotation did not run.' }
    $state = Get-DreamSkinRotationState
    if ($state.currentImage -ne $name -or (Invoke-DreamSkinRotationTick)) { throw 'Unexpected rotation order or interval.' }
  }
  Invoke-RotationSettings 'false:9' -ExpectFailure
  $null = Set-DreamSkinRotationInterval -IntervalSeconds 300
  $state = Invoke-RotationSettings
  if (-not $state.enabled -or $state.intervalSeconds -ne 300) { throw 'Workspace did not see tray settings.' }
  $null = Invoke-RotationSettings 'false:120'
  if ((Get-DreamSkinRotationState).enabled) { throw 'Workspace did not stop rotation.' }
  $path = (Get-DreamSkinThemePaths).Rotation
  foreach ($invalid in @('{"enabled":"false","intervalSeconds":10}', (' ' * 16385))) {
    [IO.File]::WriteAllText($path, $invalid)
    if ((Get-DreamSkinRotationState).enabled) { throw 'Corrupt rotation settings must stay off.' }
  }
  Write-Host 'PASS workspace and tray share rotation settings'
} finally {
  $env:LOCALAPPDATA = $original
  if (([IO.Path]::GetFullPath($temp)).StartsWith([IO.Path]::GetTempPath(), [StringComparison]::OrdinalIgnoreCase) -and
      [IO.Path]::GetFileName($temp) -match '^dreamskin-rotation-[0-9a-f]{32}$' -and (Test-Path -LiteralPath $temp)) {
    Remove-Item -LiteralPath $temp -Recurse -Force
  }
}
