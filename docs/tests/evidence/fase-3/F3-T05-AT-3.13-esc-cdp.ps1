[CmdletBinding()]
param([ValidateSet('Esc','Enter','Outside','Close','Minimize')][string]$Case='Esc',[int]$DesktopPid=28564,[int]$CdpPort=9227)
$ErrorActionPreference='Stop'
$repo='D:\Repositorios\MyLocalCamera'
$ev=Join-Path $repo 'docs\tests\evidence\fase-3'
$stamp=[DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
$base="F3-T05-$Case-$stamp"
$started=[DateTime]::UtcNow
$mock=$null
$run=Join-Path $env:LOCALAPPDATA ("Temp\opencode\lc-f3t05\"+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $run -Force|Out-Null
function Need($x,$msg){if(-not $x){throw $msg}}
function Cdp($method,$params=@{}){
 $target=Invoke-RestMethod "http://127.0.0.1:$CdpPort/json" -TimeoutSec 4|Where-Object {$_.type -eq 'page'}|Select-Object -First 1
 Need $target 'no CDP page'
 Need (([uri]$target.webSocketDebuggerUrl).Host -in @('127.0.0.1','localhost')) 'CDP endpoint not loopback'
 $ws=[Net.WebSockets.ClientWebSocket]::new()
 $cts=[Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(8))
 $ws.ConnectAsync([uri]$target.webSocketDebuggerUrl,$cts.Token).GetAwaiter().GetResult()|Out-Null
 $id=[guid]::NewGuid().GetHashCode() -band 0x7fffffff
 $req=@{id=$id;method=$method;params=$params}|ConvertTo-Json -Depth 8 -Compress
 $b=[Text.Encoding]::UTF8.GetBytes($req)
 $ws.SendAsync([ArraySegment[byte]]::new($b),[Net.WebSockets.WebSocketMessageType]::Text,$true,$cts.Token).GetAwaiter().GetResult()|Out-Null
 $buf=[byte[]]::new(65536);$answer=$null
 while(-not $answer){
  $m=[IO.MemoryStream]::new()
  do{$r=$ws.ReceiveAsync([ArraySegment[byte]]::new($buf),$cts.Token).GetAwaiter().GetResult();$m.Write($buf,0,$r.Count)}while(-not $r.EndOfMessage)
  $o=[Text.Encoding]::UTF8.GetString($m.ToArray())|ConvertFrom-Json
  if($o.id -eq $id){$answer=$o}
 }
 $ws.Dispose();$cts.Dispose()
 Need (-not $answer.error) "CDP command failed: $method"
 return $answer
}
function Eval([string]$js){
 $r=Cdp 'Runtime.evaluate' @{expression=$js;awaitPromise=$true;returnByValue=$true}
 Need (-not $r.result.exceptionDetails) 'runtime evaluate exception'
 return $r.result.result.value
}
function Capture-Dialog([string]$tag,$rect){
 $shot=Cdp 'Page.captureScreenshot' @{format='png';fromSurface=$true;captureBeyondViewport=$false;clip=@{x=[double]$rect.x;y=[double]$rect.y;width=[double]$rect.width;height=[double]$rect.height;scale=1}}
 $path=Join-Path $ev "$base.png"
 [IO.File]::WriteAllBytes($path,[Convert]::FromBase64String($shot.result.data))
 return $path
}
$mockExit=$null;$reason='';$dialogSeen=$false;$eventAttempts=@();$windowCloseMethod=$null
try{
 Need (Get-Process -Id $DesktopPid -ErrorAction SilentlyContinue) 'desktop PID missing'
 $ver=Eval '({ua:navigator.userAgent,version:window.__TAURI_INTERNALS__?"tauri":"unknown"})'
 $uri=Eval "window.__TAURI_INTERNALS__.invoke('get_connection_info').then(x=>x.qrcodeUri)"
 Need ($uri -is [string] -and $uri.StartsWith('localcamera://connect?')) 'pairing URI unavailable'
 $minimizedBefore=$null
 if($Case -eq 'Minimize'){
  Add-Type @'
using System;using System.Runtime.InteropServices;
public static class LcWinMin { [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h,int n); [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow(); }
'@ -ErrorAction SilentlyContinue
  $p=Get-Process -Id $DesktopPid;$hwnd=$p.MainWindowHandle
  Need ($hwnd -ne [IntPtr]::Zero) 'desktop main window handle unavailable for minimization'
  [void][LcWinMin]::ShowWindow($hwnd,6) # SW_MINIMIZE before mock connects
  Start-Sleep -Milliseconds 400
  $minimizedBefore=([LcWinMin]::GetForegroundWindow() -ne $hwnd)
  Need $minimizedBefore 'window did not leave foreground after SW_MINIMIZE'
 }
 # Pairing URI remains memory-only; neither URI nor token is logged or persisted.
 $state=Join-Path $run 'state.json'
 $psi=[Diagnostics.ProcessStartInfo]::new()
 $psi.FileName=Join-Path $repo 'target\debug\mock-sender.exe';$psi.WorkingDirectory=$repo
 $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
 foreach($a in @('--uri',$uri,'--state-file',$state,'--name',"F3-T05-$Case",'--seconds','3')){[void]$psi.ArgumentList.Add($a)}
 $mock=[Diagnostics.Process]::new();$mock.StartInfo=$psi;[void]$mock.Start()
 $outTask=$mock.StandardOutput.ReadToEndAsync();$errTask=$mock.StandardError.ReadToEndAsync()
 $deadline=[DateTime]::UtcNow.AddSeconds(20);$dom=$null
 do{
  $dom=Eval "(()=>{let d=document.querySelector('[role=alertdialog]');return {open:!!d,text:d?.innerText||'',buttons:[...(d?.querySelectorAll('button')||[])].map(x=>x.innerText)}})()"
  if($dom.open){$dialogSeen=$true;break};Start-Sleep -Milliseconds 200
 }while([DateTime]::UtcNow -lt $deadline)
 Need $dialogSeen 'approval dialog did not open within 20 seconds'
 $rect=Eval "(()=>{let d=document.querySelector('[role=alertdialog]');if(!d)return null;let r=d.getBoundingClientRect();return {x:r.x,y:r.y,width:r.width,height:r.height}})()"
 Need ($rect -and $rect.width -gt 0 -and $rect.height -gt 0) 'dialog screenshot bounds unavailable'
  $shotPath=Capture-Dialog $Case $rect
  if($Case -eq 'Esc'){
  $eventAttempts+='Input.dispatchKeyEvent:keyDown(Escape,key Escape,code Escape,windowsVirtualKeyCode 27,nativeVirtualKeyCode 27)'
  [void](Cdp 'Input.dispatchKeyEvent' @{type='keyDown';key='Escape';code='Escape';windowsVirtualKeyCode=27;nativeVirtualKeyCode=27})
  [void](Cdp 'Input.dispatchKeyEvent' @{type='keyUp';key='Escape';code='Escape';windowsVirtualKeyCode=27;nativeVirtualKeyCode=27})
  Start-Sleep -Milliseconds 600
  $after=Eval "!!document.querySelector('[role=alertdialog]')"
  if($after){
   $eventAttempts+='variant:Input.dispatchKeyEvent:rawKeyDown(Escape) + keyUp'
   [void](Cdp 'Input.dispatchKeyEvent' @{type='rawKeyDown';key='Escape';code='Escape';windowsVirtualKeyCode=27;nativeVirtualKeyCode=27})
   [void](Cdp 'Input.dispatchKeyEvent' @{type='keyUp';key='Escape';code='Escape';windowsVirtualKeyCode=27;nativeVirtualKeyCode=27})
   Start-Sleep -Milliseconds 600
   $after=Eval "!!document.querySelector('[role=alertdialog]')"
  }
   $result=if(-not $after){'PASS'}else{'FAIL'}
  [void]$mock.WaitForExit(10000);$mockExit=$mock.ExitCode
  $txt=$outTask.GetAwaiter().GetResult()+"`n"+$errTask.GetAwaiter().GetResult()
  $reason=if($txt -match '(?i)not_approved|NotApproved'){'not_approved'}else{'not_confirmed'}
  }elseif($Case -eq 'Enter'){
   $focus=Eval "(()=>{let d=document.querySelector('[role=alertdialog]');return d?.contains(document.activeElement)?(document.activeElement.innerText||document.activeElement.getAttribute('aria-label')||document.activeElement.tagName):''})()"
   Need ($focus -match 'Recusar|Reject') 'initial keyboard focus was not on Recusar'
   $eventAttempts+='Input.dispatchKeyEvent keyDown {key=Enter,code=Enter,windowsVirtualKeyCode=13,nativeVirtualKeyCode=13,text=CR,unmodifiedText=CR}; then keyUp {key=Enter,code=Enter,windowsVirtualKeyCode=13,nativeVirtualKeyCode=13}; initial focused control verified as Recusar'
   [void](Cdp 'Input.dispatchKeyEvent' @{type='keyDown';key='Enter';code='Enter';windowsVirtualKeyCode=13;nativeVirtualKeyCode=13;text="`r";unmodifiedText="`r"})
   [void](Cdp 'Input.dispatchKeyEvent' @{type='keyUp';key='Enter';code='Enter';windowsVirtualKeyCode=13;nativeVirtualKeyCode=13})
   Start-Sleep -Milliseconds 700;$after=Eval "!!document.querySelector('[role=alertdialog]')"
   $mockCompleted=$mock.WaitForExit(8000)
   if($mockCompleted){
    $mockExit=$mock.ExitCode
    $txt=$outTask.GetAwaiter().GetResult()+"`n"+$errTask.GetAwaiter().GetResult()
    $reason=if($txt -match '(?i)not_approved|NotApproved'){'not_approved'}else{'not_confirmed'}
   }else{$reason='mock_did_not_exit_within_8s; expiration timeout is not accepted as proof'}
   $result=if(-not $after -and $mockCompleted -and $mockExit -eq 2 -and $reason -eq 'not_approved'){'PASS'}else{'FAIL'}
  }elseif($Case -eq 'Outside'){
   $outside=Eval "(()=>{let d=document.querySelector('[role=alertdialog]'),r=d.getBoundingClientRect(),c=[[4,4],[innerWidth-4,4],[4,innerHeight-4],[innerWidth-4,innerHeight-4],[innerWidth/2,4],[innerWidth/2,innerHeight-4]];let p=c.find(([x,y])=>x>=0&&y>=0&&x<innerWidth&&y<innerHeight&&(x<r.left||x>r.right||y<r.top||y>r.bottom));return p?{x:p[0],y:p[1],outside:true}:null})()"
   Need ($outside -and $outside.outside) 'no safe outside-dialog click coordinate'
   $eventAttempts+="Input.dispatchMouseEvent mousePressed+mouseReleased at viewport coordinate ($($outside.x),$($outside.y)), confirmed outside alertdialog bounds"
   [void](Cdp 'Input.dispatchMouseEvent' @{type='mousePressed';x=[double]$outside.x;y=[double]$outside.y;button='left';clickCount=1})
   [void](Cdp 'Input.dispatchMouseEvent' @{type='mouseReleased';x=[double]$outside.x;y=[double]$outside.y;button='left';clickCount=1})
   Start-Sleep -Milliseconds 700;$after=Eval "!!document.querySelector('[role=alertdialog]')"
   $result=if(-not $after){'PASS'}else{'FAIL'}
   [void]$mock.WaitForExit(10000);$mockExit=$mock.ExitCode
   $txt=$outTask.GetAwaiter().GetResult()+"`n"+$errTask.GetAwaiter().GetResult()
   $reason=if($txt -match '(?i)not_approved|NotApproved'){'not_approved'}else{'not_confirmed'}
   if($reason -ne 'not_approved' -or $mockExit -ne 2){$result='FAIL'}
  }elseif($Case -eq 'Close'){
  $windowCloseMethod='Win32 WM_CLOSE (PostMessage to desktop main window)'
  Add-Type @'
using System;using System.Runtime.InteropServices;
public static class LcWin{[DllImport("user32.dll")]public static extern bool PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);}
'@ -ErrorAction SilentlyContinue
  $p=Get-Process -Id $DesktopPid;$hwnd=$p.MainWindowHandle
  Need ($hwnd -ne [IntPtr]::Zero) 'desktop main window handle unavailable'
  [void][LcWin]::PostMessage($hwnd,0x0010,[IntPtr]::Zero,[IntPtr]::Zero)
  [void]$mock.WaitForExit(12000);$mockExit=$mock.ExitCode
  $txt=$outTask.GetAwaiter().GetResult()+"`n"+$errTask.GetAwaiter().GetResult()
  $reason=if($txt -match '(?i)not_approved|NotApproved'){'not_approved'}else{'not_confirmed'}
  $result=if($mock.HasExited -and $reason -eq 'not_approved'){'PASS'}else{'FAIL'}
  }else{
   Add-Type -AssemblyName UIAutomationClient
   $foregroundRestored=([LcWinMin]::GetForegroundWindow() -eq $hwnd)
   $root=[System.Windows.Automation.AutomationElement]::RootElement
   $labels=@('Novo aparelho quer se conectar','New device wants to connect')
   $notificationFound=$false
   $els=$root.FindAll([System.Windows.Automation.TreeScope]::Subtree,[System.Windows.Automation.Condition]::TrueCondition)
   foreach($el in $els){if($el.Current.Name -in $labels){$notificationFound=$true;break}}
   $result=if($foregroundRestored -and $notificationFound){'PASS'}else{'PARTIAL'}
   $reason=if(-not $foregroundRestored){'window did not restore as foreground after approval arrived'}elseif(-not $notificationFound){'UIA found no Windows notification with either expected localized label; no event-log provider evidence queried'}else{'foreground and notification observed via Win32/UIA'}
  }
 $safe=[ordered]@{
  test=if($Case -eq 'Esc' -or $Case -eq 'Enter' -or $Case -eq 'Outside'){'AT-3.13'}elseif($Case -eq 'Close'){'FT-3.10'}else{'AT-3.17'}
  result=$result;startedUtc=$started.ToString('o');finishedUtc=[DateTime]::UtcNow.ToString('o')
  desktopPid=$DesktopPid;cdpAddress="127.0.0.1:$CdpPort";cdpVersion=$ver;dialogObserved=$dialogSeen
  dialogText=$dom.text;eventAttempts=@($eventAttempts);closeMethod=$windowCloseMethod
  mockExitCode=$mockExit;mockReason=$reason;uri='withheld';token='withheld';stateFileContents='withheld'
  versionInfo=@{desktopExe=(Get-Item (Join-Path $repo 'target\debug\desktop.exe')).VersionInfo.FileVersion;mockSenderExe=(Get-Item (Join-Path $repo 'target\debug\mock-sender.exe')).VersionInfo.FileVersion;os=[Environment]::OSVersion.VersionString}
  screenshotSha256=$(if($shotPath -and (Test-Path $shotPath)){(Get-FileHash $shotPath -Algorithm SHA256).Hash}else{$null})
  screenshotFile=$(if($shotPath){Split-Path $shotPath -Leaf}else{$null})
  keyboardFocus=$focus
  minimizedBeforeConnection=$minimizedBefore
  foregroundRestored=$(if($Case -eq 'Minimize'){$foregroundRestored}else{$null})
  notificationFound=$(if($Case -eq 'Minimize'){$notificationFound}else{$null})
 }
 $safe|ConvertTo-Json -Depth 6|Set-Content -Encoding utf8 (Join-Path $ev "$base.json")
 $safe|ConvertTo-Json -Depth 6 -Compress
}catch{
 $safe=[ordered]@{
   test=if($Case -eq 'Esc' -or $Case -eq 'Enter' -or $Case -eq 'Outside'){'AT-3.13'}elseif($Case -eq 'Close'){'FT-3.10'}else{'AT-3.17'}
  result='BLOCKED';stage=$_.Exception.Message;startedUtc=$started.ToString('o')
  finishedUtc=[DateTime]::UtcNow.ToString('o');desktopPid=$DesktopPid
  cdpAddress="127.0.0.1:$CdpPort";dialogObserved=$dialogSeen;uri='withheld';token='withheld'
 }
 $safe|ConvertTo-Json -Depth 5|Set-Content -Encoding utf8 (Join-Path $ev "$base.json")
 Write-Output ($safe|ConvertTo-Json -Compress)
}finally{
 if($mock -and -not $mock.HasExited){$mock.Kill();$mock.WaitForExit(3000)|Out-Null}
 if($state){Remove-Item $state -Force -ErrorAction SilentlyContinue}
 Remove-Item $run -Recurse -Force -ErrorAction SilentlyContinue
}
