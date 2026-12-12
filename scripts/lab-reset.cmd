@echo off
rem Removes the app host's lab, so the next `aspire start` installs Lembos in a new, empty account: the emulator's
rem account and everything it started there, the install's providers, and MailPit's inbox.
rem
rem   scripts\lab-reset.cmd
rem
rem Only this app host's own: what is on the network Aspire made for it, found by the hash Aspire names it with, and its
rem volumes. The platform's own app host runs a Floci too, on a network of its own, and what that one started is left
rem alone, even where it has the same names. The administrator's password is kept: it is a parameter in the app host's
rem user secrets. The image caches are kept too (ImageCache.cs): they hold what the next start would download again.
setlocal EnableExtensions EnableDelayedExpansion

for %%I in ("%~dp0..") do set "repo=%%~fI"

pushd "%repo%"
aspire stop
popd

set "network="
for /f "delims=" %%N in ('docker network ls --format "{{.Name}}" ^| findstr /r /x "aspire-persistent-network-[0-9a-f]*-Lembos\.Deploy"') do (
    if not defined network set "network=%%N"
)
if not defined network goto :volumes

set "hash=!network:aspire-persistent-network-=!"
set "hash=!hash:-Lembos.Deploy=!"

rem Floci first: while it runs, it starts again what its state says should run.
docker stop "floci-aws-!hash!" >nul 2>&1

rem What Floci started on it: the clusters, databases and caches, with their volumes, and their VPCs' networks. Not
rem Floci's image registry, a cache that every Floci on this machine shares.
set "started="
set "volumes="
set "vpcs="
for /f "delims=" %%C in ('docker ps -a --filter "label=floci=true" --filter "network=!network!" --format "{{.Names}}"') do (
    if /i not "%%C"=="floci-aws-ecr-registry" (
        set "started=!started! %%C"
        for /f "delims=" %%V in ('docker inspect -f "{{range .Mounts}}{{if eq .Type `volume`}}{{.Name}}{{println}}{{end}}{{end}}" %%C') do (
            set "volumes=!volumes! %%V"
        )
        for /f "delims=" %%W in ('docker inspect -f "{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{println}}{{end}}" %%C ^| findstr /b "floci-aws-vpc-"') do (
            set "vpcs=!vpcs! %%W"
        )
    )
)
if defined started docker rm -f !started! >nul
if defined volumes docker volume rm -f !volumes! >nul

rem Floci, its UI and MailPit: persistent, so `aspire stop` leaves them running. The VPCs' networks go once Floci,
rem also on them, has gone; a network two containers shared is listed twice, and its second removal finds nothing.
for %%M in (floci-aws floci-aws-ui mailpit) do docker rm -f "%%M-!hash!" >nul 2>&1
if defined vpcs for %%W in (!vpcs!) do docker network rm %%W >nul 2>&1

:volumes
rem Floci's account, and lembos-install's providers and lock.
docker volume rm -f lembos-deploy-floci lembos-deploy-install >nul
if exist "%repo%\aspire\Lembos.Deploy.AppHost\.lab" rmdir /s /q "%repo%\aspire\Lembos.Deploy.AppHost\.lab"

echo The lab is removed. aspire start installs it again.
endlocal
