@echo off
rem Points kubectl at the lab's cluster, for the current Command Prompt:
rem
rem   call scripts\lab-env.cmd
rem   k get pods                  kubectl in the lembos namespace
rem   lembos-admin-password       the administrator's password, also the app host's admin-password parameter
rem
rem   call scripts\lab-env.cmd northwind-dev    an environment's cluster instead, by its EKS cluster's name
rem
rem The cluster is the k3s container Floci runs for that EKS cluster: the install's, lembos, unless another is named.
rem Its API is published on a port of this machine, which k3s's own kubeconfig is pointed at: `aws eks
rem update-kubeconfig` names the address the cluster's pods use, which this machine does not reach. Call it again after
rem the lab is made anew.
rem
rem No setlocal: KUBECONFIG and the macros are meant to outlive the script, in the Command Prompt that called it.

for %%I in ("%~dp0..") do set "_lab_root=%%~fI"
set "_lab_name=%~1"
if "%_lab_name%"=="" set "_lab_name=lembos"

rem Found by what Floci labels it with: its container's name carries the region only outside Floci's default one.
set "_lab_cluster="
for /f "delims=" %%C in ('docker ps -q --filter "label=io.floci.service=eks" --filter "label=io.floci.resource-id=%_lab_name%"') do (
    if not defined _lab_cluster set "_lab_cluster=%%C"
)
if not defined _lab_cluster (
    echo Floci runs no EKS cluster named %_lab_name%. 1>&2
    goto :clean
)

rem 0.0.0.0:51234: the port is what follows the first colon.
set "_lab_port="
for /f "delims=" %%P in ('docker port %_lab_cluster% 6443/tcp') do (
    if not defined _lab_port set "_lab_port=%%P"
)
set "_lab_port=%_lab_port:*:=%"

if not exist "%_lab_root%\aspire\Lembos.Deploy.AppHost\.lab" mkdir "%_lab_root%\aspire\Lembos.Deploy.AppHost\.lab"
if "%_lab_name%"=="lembos" (
    set "KUBECONFIG=%_lab_root%\aspire\Lembos.Deploy.AppHost\.lab\kubeconfig.yaml"
) else (
    set "KUBECONFIG=%_lab_root%\aspire\Lembos.Deploy.AppHost\.lab\kubeconfig-%_lab_name%.yaml"
)
docker exec %_lab_cluster% cat /etc/rancher/k3s/k3s.yaml | powershell -NoProfile -Command "$input -replace 'https://127.0.0.1:6443', 'https://127.0.0.1:%_lab_port%' | Set-Content -Encoding ascii $env:KUBECONFIG"

doskey k=kubectl --namespace lembos $*

rem Grafana's admin user, whose password its chart generated.
doskey lembos-grafana-password=kubectl --namespace observability get secret prometheus-grafana -o go-template="{{index .data `admin-password` | base64decode}}" $T echo.

doskey lembos-admin-password=kubectl --namespace lembos get secret lembos-secrets -o go-template="{{index .data `identity-admin-password` | base64decode}}" $T echo.

:clean
set "_lab_root="
set "_lab_name="
set "_lab_cluster="
set "_lab_port="
