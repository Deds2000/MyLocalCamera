#Requires -Version 7
<#
Delega uma tarefa ao Qwen local (Strata no Docker, skill qwen-local) com prazo absoluto.
Ao vencer o prazo, encerra só a árvore de processos iniciada aqui e sai com 124.
Saída: texto da resposta em -OutFile; avisos do cliente em "<OutFile>.err".
Uso: pwsh -File scripts/agentes/Invoke-QwenTask.ps1 -PromptFile <tarefa.md> -OutFile <resposta.txt> [-TimeoutSeconds 480] [-Edit]
#>
param([Parameter(Mandatory)][string]$PromptFile, [string]$WorkDir = 'D:\Repositorios\MyLocalCamera',
      [int]$TimeoutSeconds = 600, [Parameter(Mandatory)][string]$OutFile, [switch]$Edit)
$a = @('-NoProfile','-File', "$HOME\.claude\skills\qwen-local\qwen.ps1", '-PromptFile', $PromptFile, '-WorkDir', $WorkDir)
if ($Edit) { $a += '-Edit' }
$sw = [Diagnostics.Stopwatch]::StartNew()
$p = Start-Process pwsh -ArgumentList $a -NoNewWindow -PassThru -RedirectStandardOutput $OutFile -RedirectStandardError "$OutFile.err"
if (!$p.WaitForExit($TimeoutSeconds * 1000)) { $p.Kill($true); [void]$p.WaitForExit(10000); "QWEN TIMEOUT t=$([int]$sw.Elapsed.TotalSeconds)s"; exit 124 }
$p.WaitForExit(); "QWEN exit=$($p.ExitCode) t=$([int]$sw.Elapsed.TotalSeconds)s"; exit $p.ExitCode
