  Add-Type -Path (Join-Path $PSScriptRoot 'F3T10OwnedJob.cs')
  Add-Type -Path (Join-Path $PSScriptRoot 'F3T10PairingBroker.cs')
   Add-Type -Path (Join-Path $PSScriptRoot 'F3T10InstrumentationCapture.cs')
   Add-Type -Path (Join-Path $PSScriptRoot 'F3T10WindowCommands.cs')
 Add-Type -AssemblyName UIAutomationClient; Add-Type -AssemblyName UIAutomationTypes
 $job=[F3T10OwnedJob]::CreateKillOnClose()
 if(Get-Process desktop -ErrorAction SilentlyContinue){throw 'UNRELATED_DESKTOP_EXISTS'}
 if(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue|Where-Object LocalPort -in @(1420,48650,9230)){throw 'REQUIRED_PORT_OCCUPIED'}
  $appApk=Join-Path $Repo 'mobile\android\app\build\outputs\apk\debug\app-debug.apk'
  $testApk=Join-Path $Repo 'mobile\android\app\build\outputs\apk\androidTest\debug\app-debug-androidTest.apk'
  $appSourceRoot=Join-Path $Repo 'mobile\android\app\src\main'
  $testSourceRoot=Join-Path $Repo 'mobile\android\app\src\androidTest'
  $appBuildSource=Join-Path $Repo 'mobile\android\app\build.gradle'
  if(!(Test-Path $appApk)-or !(Test-Path $testApk)-or !(Test-Path $appSourceRoot)-or
    !(Test-Path $testSourceRoot)-or !(Test-Path $appBuildSource)){throw 'ANDROID_TEST_APKS_MISSING'}
  $latestAppSource=@((Get-ChildItem -LiteralPath $appSourceRoot -File -Recurse).LastWriteTimeUtc)+
    @((Get-Item -LiteralPath $appBuildSource).LastWriteTimeUtc)
  $latestTestSource=@((Get-ChildItem -LiteralPath $testSourceRoot -File -Recurse).LastWriteTimeUtc)+
    @((Get-Item -LiteralPath $appBuildSource).LastWriteTimeUtc)
  $latestAppSourceUtc=$latestAppSource|Sort-Object|Select-Object -Last 1
  $latestTestSourceUtc=$latestTestSource|Sort-Object|Select-Object -Last 1
  if((Get-Item -LiteralPath $appApk).LastWriteTimeUtc -lt $latestAppSourceUtc -or
    (Get-Item -LiteralPath $testApk).LastWriteTimeUtc -lt $latestTestSourceUtc){
    throw 'ANDROID_TEST_APKS_STALE'
  }
  $adbPath=(Get-Command adb.exe -ErrorAction Stop).Source
  $androidDevice=Get-Lt302AndroidDevice -AdbTransport $AdbTransport
  try { Assert-Lt302MonitorTransport -TransportSerial $monitorTransportSerial -DeviceSerial $androidDevice.Serial }
  finally { $monitorTransportSerial=$null }
  $packageState=Test-Lt302AndroidPackages -Serial $androidDevice.Serial
  if($packageState.PreexistingProcess){throw 'ANDROID_PACKAGES_NOT_SAFE_TO_START'}
  [void](Invoke-Lt302AdbPrivate -Arguments @('-s',$androidDevice.Serial,'install','-r',$appApk) -TimeoutSeconds 90)
  [void](Invoke-Lt302AdbPrivate -Arguments @('-s',$androidDevice.Serial,'install','-r','-t',$testApk) -TimeoutSeconds 90)
  $installedState=Test-Lt302AndroidPackages -Serial $androidDevice.Serial
  if(!$installedState.PackagesInstalled-or $installedState.PreexistingProcess){throw 'ANDROID_PACKAGES_NOT_SAFE_TO_START'}
  $metrics.androidPreflight=@{deviceConnected=$true;packagesInstalled=$installedState.PackagesInstalled;preexistingProcesses=$packageState.PreexistingProcess;localArtifactsInstalled=$true;networkAddressCount=$androidDevice.Addresses.Count}
   $isolatedAppData=Join-Path (Join-Path $env:LOCALAPPDATA 'Temp\opencode') ('localcamera-f3t10-appdata-'+[guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($isolatedAppData)
  $previousAppData=$env:APPDATA
  $env:APPDATA=$isolatedAppData
  try{$runtime=Start-RuntimeWaiter (Get-Command pwsh).Source}finally{$env:APPDATA=$previousAppData}
