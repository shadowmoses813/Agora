#requires -Version 7.3
<#
.SYNOPSIS
更新已从 shadowmoses813/Agora 安装并启用的 Codex Windows 桌面插件。
.DESCRIPTION
默认只更新一次。-CheckOnly 在临时目录获取公开市场快照并核验版本，不安装。
-EnableDaily 执行一次并为当前用户注册每日 09:00 检查。-DisableDaily 取消。
仅支持正式 2.x，拒绝变更连接、权限、插件来源或增加脚本。不会登录、订阅或发信。
脚本自身不在线更新。ChatGPT 上传的 ZIP 和保存在云端的任务指令不受影响。
#>
[CmdletBinding(DefaultParameterSetName='Once')]
param(
  [Parameter(ParameterSetName='Check')][switch]$CheckOnly,
  [Parameter(ParameterSetName='Enable')][switch]$EnableDaily,
  [Parameter(ParameterSetName='Disable')][switch]$DisableDaily,
  [Parameter(ParameterSetName='Daily',DontShow)][string]$ScheduledHome
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if(!$IsWindows){throw '请在 Windows 的 PowerShell 7.3 或更高版本运行。'}
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$market='agora-marketplace'
$slug='agora-market-beta'
$selector="$slug@$market"
$repo='https://github.com/shadowmoses813/Agora.git'
$user=[Security.Principal.WindowsIdentity]::GetCurrent()
$taskName='Agora-Plugin-Update-'+$user.User.Value
$taskDescription='Agora 2.x desktop updater for '+$user.User.Value
if($DisableDaily){
  $task=Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue
  if($task){
    if($task.Description -cne $taskDescription -or $task.Principal.UserId -notin @($user.Name,$user.User.Value)){
      throw '同名任务与当前用户的 Agora 更新任务不符，未更改。'
    }
    Unregister-ScheduledTask -TaskPath '\' -TaskName $taskName -Confirm:$false
  }
  Write-Output '已关闭 Agora 当前用户每日更新。'
  return
}
if($ScheduledHome){$env:CODEX_HOME=$ScheduledHome}
$codexHome=$env:CODEX_HOME ?? (Join-Path $HOME '.codex')
if(![IO.Path]::IsPathFullyQualified($codexHome) -or ![IO.Directory]::Exists($codexHome)){throw '未找到 Codex 用户目录。'}
$codexHome=[IO.Path]::TrimEndingDirectorySeparator($codexHome)
$root=Join-Path $codexHome ".tmp/marketplaces/$market"
$cache=Join-Path $codexHome "plugins/cache/$market/$slug"
$source=Join-Path $root "plugins/$slug"
$codex=Get-Command codex.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
if(!$codex){
  $app=Get-AppxPackage -Name OpenAI.Codex | Select-Object -First 1
  if(!$app){throw '请先安装支持插件市场的 Codex CLI。'}
  $codex=Join-Path $app.InstallLocation 'app/resources/codex.exe'
}
if(!(Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue)){
  $gitDir=Join-Path $HOME '.cache/codex-runtimes/codex-primary-runtime/dependencies/native/git/cmd'
  if(![IO.File]::Exists((Join-Path $gitDir 'git.exe'))){throw '未找到 Git for Windows。'}
  $env:PATH=$gitDir+';'+$env:PATH
}
$env:GIT_TERMINAL_PROMPT='0'
$env:GCM_INTERACTIVE='Never'

function Invoke-AgoraPluginCli {
  $output=& $codex plugin @args --json
  if($LASTEXITCODE -ne 0){throw 'Codex 插件命令失败，已停止。'}
  ($output -join [char]10) | ConvertFrom-Json -AsHashtable
}
function Assert-AgoraSource($item){
  if(!$item['marketplaceSource'] -or $item.marketplaceSource.sourceType -cne 'git' -or $item.marketplaceSource.source -cne $repo){
    throw '同名市场来源不符，已停止。'
  }
}
function Get-AgoraInstallation {
  $matchesMarket=@((Invoke-AgoraPluginCli marketplace list).marketplaces | Where-Object name -CEQ $market)
  if($matchesMarket.Count -ne 1){throw '未找到唯一的 Agora GitHub 市场。'}
  Assert-AgoraSource $matchesMarket[0]
  if($matchesMarket[0].root -ne $root){throw '市场缓存路径不符，已停止。'}
  $branch=& git.exe -C $root branch --show-current
  if($LASTEXITCODE -ne 0 -or $branch -cne 'main'){throw '只更新 GitHub 市场 main 分支，未改动固定版本。'}
  $list=Invoke-AgoraPluginCli list --marketplace $market
  $entries=@($list.installed | Where-Object pluginId -CEQ $selector)
  if($entries.Count -ne 1 -or !$entries[0].enabled -or !$entries[0].installed){
    throw '请先正常安装并启用 Agora。更新器不会恢复已停用或卸载的插件。'
  }
  $entry=$entries[0]
  Assert-AgoraSource $entry
  if($entry.source.source -cne 'local' -or $entry.source.path -ne $source -or $entry.authPolicy -cne 'ON_INSTALL'){
    throw '插件路径或认证方式不符，已停止。'
  }
  $version=ConvertTo-AgoraVersion $entry.version
  if((Read-AgoraPackage (Join-Path $cache $version.ToString())) -ne $version){throw '已安装版本与插件缓存不符。'}
  return $version
}
function ConvertTo-AgoraVersion([string]$value){
  if($value -cnotmatch '^2\.(0|[1-9][0-9]{0,7})\.(0|[1-9][0-9]{0,7})$'){throw '仅支持正式发布的 Agora 2.x 版本。'}
  return [version]$value
}
function Read-AgoraPackage($dir){
  $skill="skills/$slug/SKILL.md"
  $allowed=@('plugin.json','mcp.json','skills',"skills/$slug",$skill)
  $files=@(Get-ChildItem -LiteralPath $dir -Force -Recurse)
  if((Get-Item -LiteralPath $dir -Force).LinkType -or $files.Count -ne $allowed.Count){throw '插件目录结构异常。'}
  foreach($item in $files){
    $path=[IO.Path]::GetRelativePath($dir,$item.FullName).Replace('\','/')
    if($item.LinkType -or $path -cnotin $allowed -or (!$item.PSIsContainer -and $item.Length -gt 131072)){
      throw '插件出现额外文件、链接或超大内容，未安装。'
    }
  }
  # Pin the complete public 2.1 MCP configuration, including OAuth URLs,
  # server name, transport, DCR, resource and the single market:simulate scope.
  $mcp=[IO.File]::ReadAllText((Join-Path $dir 'mcp.json')).ReplaceLineEndings([string][char]10).Trim()
  $digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($mcp)))
  if($digest -cne 'E418788A9C540E42AACBD6448555CFC9522BC8DA516A25F102DF7225DE54C1EC'){
    throw 'MCP 或 OAuth 配置与原版不符，拒绝自动更新。'
  }
  $p=Get-Content -LiteralPath (Join-Path $dir 'plugin.json') -Raw | ConvertFrom-Json -AsHashtable
  $ext=$p.extensions['com.openai']
  if($p.name -cne $slug -or $p['$schema'] -cne 'https://agent-plugins.org/schemas/1.0.0/plugin.schema.json' -or
     $p.Count -ne 5 -or !$p.description -or $p.extensions.Count -ne 1 -or $ext.Count -ne 2 -or
     !$ext.interface -or $ext.onboardingSkill -cne "./$skill"){throw '插件清单不符，已停止。'}
  $md=[IO.File]::ReadAllText((Join-Path $dir $skill)).ReplaceLineEndings([string][char]10)
  if(!$md.StartsWith("---`nname: $slug`n") -or !$md.Contains('https://agora-app-43-163-94-72.sslip.io/mcp')){
    throw '插件技能与原市场不符。'
  }
  return ConvertTo-AgoraVersion $p.version
}
function Get-AgoraCandidate($stage){
  $url=& git.exe ls-remote --get-url $repo
  if($LASTEXITCODE -ne 0 -or $url -cne $repo){throw '检测到 Git 地址重写，未更新。'}
  # Use an existing local Windows proxy only when Git has no explicit proxy.
  # These settings are scoped to this single anonymous public clone.
  $options=@('-c','credential.helper=','-c','http.lowSpeedLimit=1','-c','http.lowSpeedTime=35')
  if(!$env:HTTPS_PROXY -and !$env:ALL_PROXY -and !$env:NO_PROXY){
    & git.exe config --get-urlmatch http.proxy $repo *> $null
    if($LASTEXITCODE -eq 1){
      $uri=[uri]$repo
      $network=[Net.Http.HttpClient]::DefaultProxy
      $proxy=$network.GetProxy($uri)
      if($proxy -and $proxy.IsLoopback -and $proxy.Scheme -in @('http','https') -and
         !$proxy.UserInfo -and !$network.IsBypassed($uri)){
        $options+=@('-c',('http.proxy='+$proxy.GetLeftPart([UriPartial]::Authority)))
      }
    }
  }
  & git.exe @options clone --quiet --depth 1 --no-tags --single-branch --branch main -- $repo $stage
  if($LASTEXITCODE -ne 0){throw '未能获取公开市场快照，保留已有安装。'}
  foreach($name in '.agents','.agents/plugins','.agents/plugins/marketplace.json','plugins'){
    if((Get-Item -LiteralPath (Join-Path $stage $name) -Force).LinkType){throw '市场快照包含目录链接，未安装。'}
  }
  $manifest=Get-Content -LiteralPath (Join-Path $stage '.agents/plugins/marketplace.json') -Raw | ConvertFrom-Json -AsHashtable
  $plugin=$manifest.plugins[0]
  if($manifest.name -cne $market -or $manifest.plugins.Count -ne 1 -or $plugin.name -cne $slug -or
     $plugin.source.source -cne 'local' -or $plugin.source.path -cne "./plugins/$slug" -or
     $plugin.policy.authentication -cne 'ON_INSTALL' -or $plugin.policy.installation -cne 'AVAILABLE'){
    throw '市场清单已变化，拒绝更新。'
  }
  return Read-AgoraPackage (Join-Path $stage "plugins/$slug")
}

$installed=Get-AgoraInstallation
# The CLI's marketplace upgrade may reinstall even a same-version plugin.
# Only inspect a fresh copy, and only install the exact snapshot we checked.
$stage=[IO.Directory]::CreateTempSubdirectory('agora-github-')
try{
  $candidate=Get-AgoraCandidate $stage.FullName
  if($candidate -le $installed){
    Write-Output "Agora $installed 已安装，市场版本 $candidate，未重装。"
  }elseif($CheckOnly){
    Write-Output "Agora $installed 可更新至 $candidate，本次仅检查。"
  }else{
    if((Get-AgoraInstallation) -ne $installed){throw '安装状态已变化，停止本次更新。'}
    # Command-local marketplace selection. The saved GitHub source, credentials
    # and OAuth connection are not edited by the updater.
    $snapshot='marketplaces.'+$market+'={source_type="local",source="'+$stage.FullName.Replace('\','/')+'"}'
    $updated=Invoke-AgoraPluginCli add $selector -c $snapshot
    if($updated.pluginId -cne $selector -or $updated.version -cne $candidate.ToString() -or (Get-AgoraInstallation) -ne $candidate){
      throw '更新后未能核验相同插件和目标版本，请检查 Codex 插件列表。'
    }
    Write-Output "Agora $installed 已更新至 $candidate。请在新会话核验 sg_status，已有订阅任务的指令可能需要刷新。"
  }
}finally{
  $temp=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
  $created=Get-Item -LiteralPath $stage.FullName -Force
  if(!$created.LinkType -and $created.Parent.FullName -eq $temp -and $created.Name -match '^agora-github-[a-zA-Z0-9.]+$'){
    Remove-Item -LiteralPath $created.FullName -Recurse -Force
  }
}
if($EnableDaily){
  $dir=Join-Path $codexHome 'agora-updater'
  $null=New-Item -ItemType Directory -Path $dir -Force
  if((Get-Item -LiteralPath $dir -Force).LinkType){throw '不支持链接的更新器目录。'}
  $copy=Join-Path $dir 'Update-Agora.ps1'
  if([IO.File]::Exists($copy)){
    if((Get-Item -LiteralPath $copy -Force).LinkType -or (Get-FileHash -LiteralPath $copy).Hash -cne (Get-FileHash -LiteralPath $PSCommandPath).Hash){
      throw '更新器目录中存在其他脚本，未覆盖。'
    }
  }else{Copy-Item -LiteralPath $PSCommandPath -Destination $copy}
  $arguments='-NoProfile -NonInteractive -WindowStyle Hidden -File "'+$copy+'" -ScheduledHome "'+$codexHome+'"'
  $action=New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'pwsh.exe') -Argument $arguments -WorkingDirectory $dir
  $trigger=New-ScheduledTaskTrigger -Daily -At '09:00'
  $principal=New-ScheduledTaskPrincipal -UserId $user.Name -LogonType Interactive -RunLevel Limited
  $settings=New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
  Register-ScheduledTask -TaskPath '\' -TaskName $taskName -Description $taskDescription -Action $action -Trigger $trigger -Principal $principal -Settings $settings | Out-Null
  Write-Output '已为当前登录用户启用每日 09:00 更新。可使用 -DisableDaily 取消。'
}
