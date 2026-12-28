param(
    [switch]$NoticesOnly,
    [switch]$Android
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$pins = Get-Content -Raw (Join-Path $PSScriptRoot flutter.json) | ConvertFrom-Json
$version = $pins.flutter
$revision = $pins.revision
$sdk = Join-Path $env:RUNNER_TEMP flutter

if (!(Test-Path (Join-Path $sdk .git))) {
    git clone --quiet --depth 1 --branch $version https://github.com/flutter/flutter.git $sdk
}
if ((git -C $sdk rev-parse HEAD) -ne $revision) {
    throw 'Flutter revision mismatch'
}

$bin = Join-Path $sdk bin
Add-Content -LiteralPath $env:GITHUB_PATH -Value $bin -Encoding utf8
$env:PATH = "$bin$([IO.Path]::PathSeparator)$env:PATH"
flutter --version
if ($NoticesOnly) {
    python tools/offline_models.py --notices-only
} else {
    python tools/offline_models.py
}
flutter pub get --enforce-lockfile

if ($Android) {
    $gradleHome = $env:GRADLE_USER_HOME
    if (!$gradleHome) { $gradleHome = Join-Path $HOME .gradle }
    $init = Join-Path $gradleHome init.d
    New-Item -Path $init -ItemType Directory -Force | Out-Null
    # The included Flutter build resolves its classpath before the app repositories.
    @'
beforeSettings { settings ->
    def sdkBuild = new File(System.getenv('RUNNER_TEMP'), 'flutter/packages/flutter_tools/gradle')
    if (settings.settingsDir != sdkBuild) return
    def centralMirror = { repositories ->
        repositories.maven {
            url = 'https://maven-central.storage-download.googleapis.com/maven2/'
        }
    }
    centralMirror(settings.pluginManagement.repositories)
    settings.pluginManagement.repositories.gradlePluginPortal()
    centralMirror(settings.dependencyResolutionManagement.repositories)
}
'@ | Set-Content -LiteralPath (Join-Path $init flutter-kotlin.gradle) -Encoding utf8
}
