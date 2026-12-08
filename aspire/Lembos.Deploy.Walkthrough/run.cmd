@echo off
rem Runs the walkthrough against the quickstart this repository's app host runs.
rem
rem   run.cmd            against the quickstart as it is: it must be fresh, or the test is inconclusive
rem   run.cmd --fresh    makes the quickstart anew first: scripts\lab-reset.cmd, then aspire start
setlocal EnableExtensions

for %%I in ("%~dp0.") do set "here=%%~fI"
for %%I in ("%~dp0..\..") do set "repo=%%~fI"

if /i not "%~1"=="--fresh" goto :test

call "%repo%\scripts\lab-reset.cmd"
if errorlevel 1 exit /b 1

pushd "%repo%"
aspire start
set "started=%errorlevel%"
popd
if not "%started%"=="0" exit /b %started%

rem Up when the chart's services are: the Portal answers by sending a browser to Identity. A runner installs more
rem slowly than a laptop, so the wait is twice what a first start takes there.
echo Waiting for the platform to answer...
set /a tries=0
:wait
set "code="
for /f %%C in ('curl -sk -o NUL -w "%%{http_code}" https://portal.dev.localhost:4433/') do set "code=%%C"
if "%code%"=="302" goto :test
set /a tries+=1
if %tries% geq 240 goto :silent
timeout /t 5 /nobreak >nul
goto :wait

rem The install's own output is kept only by the running app host, so it is shown here, before anything stops it.
:silent
echo The platform did not answer within 20 minutes. What the install said: 1>&2
pushd "%repo%"
aspire logs lembos-install --non-interactive 1>&2
popd
exit /b 1

:test
rem Run as the test application it is, not through dotnet test, which keeps the test's output until it ends: run
rem directly, MSTest echoes each line of progress as it happens (testconfig.json), and that is the progress shown.
rem A test that could not run, inconclusive on a lab that is not up or not fresh, fails the run rather than passing it.
dotnet run --project "%here%" -- --progress off --minimum-expected-tests 1
exit /b %errorlevel%
