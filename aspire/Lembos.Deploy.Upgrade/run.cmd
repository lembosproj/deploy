@echo off
rem Upgrades the lab from the last release to this checkout, and checks that nothing was lost on the way.
rem
rem   run.cmd           from the newest release tag before this commit
rem   run.cmd v1.0.5    from that release
rem
rem It makes the lab anew: everything the lab holds is removed first, as scripts\lab-reset.cmd does.
setlocal EnableExtensions

for %%I in ("%~dp0.") do set "here=%%~fI"
for %%I in ("%~dp0..\..") do set "repo=%%~fI"
set "lab=%repo%\aspire\Lembos.Deploy.AppHost"
set "override=%lab%\lembos-install\override"
if not defined UPGRADE_STATE set "UPGRADE_STATE=%repo%\artifacts\upgrade"

set "release=%~1"
if not defined release (
  for /f %%T in ('powershell -NoProfile -Command "git -C '%repo%' tag --list 'v*.*.*' --sort=-v:refname --merged HEAD --no-contains HEAD | Where-Object { $_ -notmatch '-' } | Select-Object -First 1"') do set "release=%%T"
)
if not defined release (
  echo No release tag comes before this commit. Fetch the tags: git fetch --tags 1>&2
  exit /b 1
)
echo Upgrading from %release%.

if exist "%override%" rmdir /s /q "%override%"
if exist "%UPGRADE_STATE%" rmdir /s /q "%UPGRADE_STATE%"
mkdir "%override%\deploy\charts" "%UPGRADE_STATE%"

rem ── The release ──

rem Its example and module, its lab settings, and the chart it published, as a person who installed it has them.
git -C "%repo%" archive -o "%override%\release.tar" %release% terraform || goto :failed
tar -x -f "%override%\release.tar" -C "%override%\deploy" || goto :failed
del "%override%\release.tar"
git -C "%repo%" show "%release%:aspire/Lembos.Deploy.AppHost/lembos-install/terraform.tfvars" > "%override%\terraform.tfvars" || goto :failed
powershell -NoProfile -Command "@{ chart = @{ version = '%release:~1%' } } | ConvertTo-Json | Set-Content -Encoding ascii '%override%\chart.auto.tfvars.json'"
git -C "%repo%" show "%release%:aspire/Lembos.Deploy.AppHost/values.aspire.yaml" > "%override%\release-values.yaml" || goto :failed
call :sample_on "%override%\release-values.yaml" "%override%\values.yaml" || goto :failed

call "%repo%\scripts\lab-reset.cmd" || goto :failed
pushd "%repo%"
aspire start
popd
call :wait_for_install || goto :failed
call :check BeforeTheUpgrade_TheSampleIsBuilt_AndWhatItHoldsIsRecorded || goto :failed

rem ── The upgrade ──

rem This checkout over it, applied as every start applies: terraform apply, which upgrades the Helm release.
rmdir /s /q "%override%\deploy"
del "%override%\terraform.tfvars" "%override%\chart.auto.tfvars.json" "%override%\release-values.yaml"
call :sample_on "%lab%\values.aspire.yaml" "%override%\values.yaml" || goto :failed
pushd "%repo%"
aspire stop
aspire start
popd
call :wait_for_install || goto :failed
call :check AfterTheUpgrade_NothingIsLost || goto :failed

rmdir /s /q "%override%"
exit /b 0

:failed
if exist "%override%" rmdir /s /q "%override%"
exit /b 1

rem The lab's values with the Northwind sample on: its organization, catalog, blueprints and credentials, and its
rem sandbox environment, built in the lab's account. Its production environment waits for an approval.
:sample_on
powershell -NoProfile -Command "$values = Get-Content -Raw '%~1'; $on = [regex]::Replace($values, '(?m)(^  sampleData:\r?\n(?:    .*\r?\n)*?    enabled: )false', '${1}true'); if ($on -eq $values) { Write-Error 'The values have no sampleData to turn on.'; exit 1 }; Set-Content -NoNewline -Encoding utf8 '%~2' $on"
exit /b %errorlevel%

rem Until the install has finished: lembos-install exits 0 once every pod of the chart is ready, after `helm upgrade`
rem too. A runner installs more slowly than a laptop, so the wait is 30 minutes.
:wait_for_install
echo Waiting for the install to finish...
powershell -NoProfile -Command "Set-Location '%repo%'; for ($i = 0; $i -lt 360; $i++) { $r = aspire describe lembos-install --format Json --non-interactive --nologo 2>$null | ConvertFrom-Json; if ($r.resources) { $r = $r.resources[0] }; $code = if ($null -ne $r.exitCode) { $r.exitCode } else { $r.properties.'resource.exitCode' }; if ($r.state -in 'Exited', 'Finished' -and \"$code\" -eq '0') { exit 0 }; if ($r.state -eq 'FailedToStart' -or ($r.state -in 'Exited', 'Finished' -and \"$code\" -ne '')) { break }; Start-Sleep 5 }; exit 1"
if not errorlevel 1 exit /b 0
rem The install's own output is kept only by the running app host, so it is shown here, before anything stops it.
echo The install did not finish. What it said: 1>&2
pushd "%repo%"
aspire logs lembos-install --non-interactive 1>&2
popd
exit /b 1

rem One check of Upgrade.cs, run as the test application it is, so its progress shows as it happens.
:check
dotnet run --project "%here%" -- --progress off --minimum-expected-tests 1 --filter "Name=%~1"
exit /b %errorlevel%
