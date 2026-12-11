# TecnicoPc — Toolkit profesional de soporte Windows

Colección de scripts orientados al **diagnóstico reproducible** y a la
**reparación escalonada** de equipos con Windows 10 y Windows 11. El objetivo
no es ejecutar una batería de comandos “por las dudas”, sino reunir evidencia,
aislar la capa que falla, aplicar la intervención mínima necesaria y dejar un
registro útil para seguimiento o escalamiento.

> [!IMPORTANT]
> Ningún script puede garantizar la resolución de fallas causadas por hardware,
> firmware, cableado, puntos de acceso, ISP, servicios externos, controladores
> defectuosos o políticas corporativas. En equipos administrados, respetá los
> procedimientos de la organización y escalá al responsable de infraestructura.

## Requisitos

- Windows 10 u 11.
- Windows PowerShell 5.1, incluido de fábrica en esas versiones.
- Una cuenta con permisos de administrador para las acciones indicadas en la
  [matriz operativa](#matriz-operativa).
- Copia de seguridad verificada antes de cualquier reparación de disco o cuando
  existan indicios de daño físico.
- Conectividad a Windows Update o una fuente de reparación compatible para
  determinadas operaciones de DISM.

## Inicio rápido

1. Descargá o cloná el repositorio en una carpeta local.
2. Leé [Seguridad y alcance](docs/SAFETY.md), especialmente si la sesión es
   remota, el equipo usa VPN/IP fija o se sospecha una falla de disco.
3. Cerrá aplicaciones y guardá el trabajo del usuario.
4. Abrí **Terminal**, **PowerShell** o **Símbolo del sistema**. Las acciones core
   que requieren privilegios solicitan elevación UAC y conservan el código de
   salida; aceptala sólo después de revisar la matriz. El motor de red preserva
   primero el diagnóstico y retorna `21` para que repitas la reparación desde
   una consola elevada.
5. Empezá por el script de **diagnóstico** correspondiente al síntoma. No uses
   `99-full-safe-repair.bat` como sustituto de un diagnóstico técnico.
6. Revisá el resumen y los archivos creados en `logs\` antes de escalar a una
   reparación más invasiva.
7. Reiniciá solamente cuando el script lo indique o cuando la acción aplicada
   lo requiera.

Ejemplo desde una consola:

```bat
cd /d C:\ruta\a\TecnicoPc
Scripts\01-system-info.bat
```

Para una incidencia de red, usá el flujo específico:

```bat
Scripts\08-network-repair.bat -DiagnoseOnly
```

Antes de elegir una acción disruptiva, consultá
[Diagnóstico y reparación de red](docs/NETWORK-TROUBLESHOOTING.md).

`08-network-repair.bat` también admite `-Repair` (diagnóstico más reparación
interactiva) y `-NonInteractive` (sólo medidas conservadoras habilitadas por la
causa; nunca limpia DNS ni ejecuta resets). Si se abre el BAT sin argumentos,
inicia `-Repair`; el modo explícito `-DiagnoseOnly` es el punto de partida
recomendado para preservar conectividad y evidencia. Para aislar una interfaz
sin comodines:

```bat
Scripts\08-network-repair.bat -DiagnoseOnly -InterfaceAlias "Wi-Fi"
```

El scope se aplica a las capas locales. En Windows PowerShell 5.1 las pruebas
DNS/TCP/HTTPS siguen siendo globales y, por honestidad, un resultado con
`-InterfaceAlias` queda como máximo en `Degraded` (`10`).

Las acciones disruptivas quedan bloqueadas tanto si la detección remota falla
como si encuentra RDP/SSH/WinRM u otra sesión de administración conocida. No hay
override remoto. Un HTTP `5xx` demuestra transporte HTTPS y se atribuye al
servicio externo; no dispara un reset local.

Los lanzadores BAT pausan sólo cuando se abren sin argumentos para uso manual.
Una invocación con argumentos se considera automatización y no pausa; la
variable `TECNICOPC_NO_PAUSE=1` también deshabilita la pausa. El helper
`00-admin-check.bat` devuelve `5` cuando el proceso no está elevado: no debe
interpretarse como una falla genérica.

## Modelo operativo

El toolkit separa cuatro tipos de intervención:

| Clase | Qué hace | Regla profesional |
|---|---|---|
| **Diagnóstico** | Observa, exporta o verifica sin buscar modificar el estado. | Ejecutar primero y conservar evidencia. |
| **Reparación conservadora** | Corrige componentes acotados con cambios conocidos y de bajo alcance. | Aplicar sólo cuando la evidencia apunta a ese componente. |
| **Reparación disruptiva** | Interrumpe servicios o conectividad, restablece estado o invalida cachés. | Confirmar impacto, acceso alternativo y plan de recuperación. |
| **Acción avanzada** | Puede requerir reinicio prolongado o aumentar el riesgo operativo. | Requiere criterio técnico, respaldo y ventana de mantenimiento. |

## Matriz operativa

**Riesgo** describe el impacto posible, no la probabilidad de éxito.

| Script | Función principal | Clase / riesgo | Elevación UAC | Reinicio |
|---|---|---:|:---:|:---:|
| `_run-toolkit.bat` | Lanzador común interno para acciones core. | Soporte / bajo | Según acción | Según acción |
| `00-admin-check.bat` | Helper de compatibilidad para comprobar privilegios. | Soporte / bajo | No ejecutar solo | No |
| `01-system-info.bat` | Inventario de sistema, hardware y red. | Diagnóstico / bajo | No | No |
| `02-health-report.bat` | Salud general, espacio, servicios y eventos recientes. | Diagnóstico / bajo | No | No |
| `03-disk-check-readonly.bat` | Comprobación lógica del volumen sin reparación. | Diagnóstico / bajo¹ | Sí | No |
| `04-sfc-verify.bat` | Verificación multestado de archivos protegidos. | Diagnóstico / bajo | Sí | Propaga `3010` |
| `05-dism-scan.bat` | Comprobación multestado de la imagen de Windows. | Diagnóstico / bajo | Sí | Propaga `3010` |
| `06-sfc-repair.bat` | VerifyOnly; repara sólo con evidencia `Repairable` y verifica después. | Conservadora / medio | Sí | Propaga `3010` |
| `07-dism-restorehealth.bat` | Check/ScanHealth; repara sólo con evidencia `Repairable` y verifica después. | Conservadora / medio | Sí | Propaga `3010` |
| `08-network-repair.bat` | Diagnóstico por capas y reparación escalonada de red. | Diagnóstico a disruptiva | Sólo para reparar | `23` tras DHCP/reset pendiente |
| `09-windows-update-repair.bat` | Mantenimiento transaccional serializado de cachés y servicios de Windows Update. | Disruptiva / medio | Sí | No obligatorio² |
| `10-defender-scan.bat` | Análisis completo con Microsoft Defender. | Diagnóstico / bajo | Sí | No obligatorio² |
| `11-temp-clean-safe.bat` | Limpieza no elevada de `.tmp`/`.temp` directos en el Temp canónico del usuario. | Conservadora / bajo | **No** | No |
| `12-startup-diagnostics.bat` | Inventario de inicio y procesos. | Diagnóstico / bajo | No | No |
| `13-eventlog-export.bat` | Exportación de eventos de Sistema y Aplicación. | Diagnóstico / bajo | Sí | No |
| `14-disk-repair-scheduled.bat` | Solicita y verifica una comprobación automática del volumen al arrancar. | Avanzada / medio¹ | Sí | `3010` sólo si quedó efectiva |
| `15-ram-test-launcher.bat` | Apertura del Diagnóstico de memoria de Windows. | Diagnóstico / medio | No | La UI lo coordina; no automático |
| `16-docker-prereq-check.bat` | Diagnóstico de virtualización, WSL2/Hyper-V, RAM, disco y estado de Docker. | Diagnóstico / bajo | No | Propaga `3010` si hay reinicio pendiente |
| `17-docker-setup.bat` | Prepara WSL2/virtualización e instala Docker Desktop (o `-PrepareOnly`). | Conservadora a avanzada / medio | Sí | `3010` tras habilitar características |
| `99-full-safe-repair.bat` | Flujo amplio de diagnóstico y reparación del sistema. | Mixta / medio | Sí | Propaga `3010` si corresponde |
| `check disk completo.bat` | Wrapper heredado hacia `14-disk-repair-scheduled.bat`. | **Deprecado** | Sí | Propaga resultado verificado |
| `SFC-completo.bat` | Wrapper heredado hacia el flujo seguro de `99-full-safe-repair.bat`. | **Deprecado** | Sí | Propaga `3010` |

¹ Si hay ruidos, desconexiones, errores SMART, lentitud extrema de E/S o datos
irremplazables, **detené las pruebas intensivas y priorizá el respaldo o la
clonación**. “Sólo lectura” no equivale a “sin estrés” para un dispositivo
físicamente degradado.

² El resumen puede recomendar reiniciar según el resultado, pero el script no
lo declara obligatorio salvo que retorne explícitamente `3010`.

## Catálogo por objetivo

### Inventario y evidencia

- `01-system-info.bat`: contexto del equipo antes de intervenir.
- `02-health-report.bat`: resumen de salud, espacio, reinicio pendiente,
  servicios críticos y eventos recientes.
- `12-startup-diagnostics.bat`: procesos y elementos de inicio.
- `13-eventlog-export.bat`: eventos nativos para análisis en Visor de eventos.

### Integridad de Windows

- `04-sfc-verify.bat` y `05-dism-scan.bat`: no infieren salud por un exit code
  aislado. Clasifican `Clean`, `Repairable`, `Unrepaired`, `Unrepairable`,
  `Unknown` o `Failed` a partir de evidencia reconocida.
- `07-dism-restorehealth.bat` y `06-sfc-repair.bat`: clasifican además
  `Repaired` y vuelven a verificar la postcondición. Si la salida no es
  concluyente, retornan parcial (`4`) en lugar de anunciar éxito.

### Disco, memoria, virtualización y seguridad

- `03-disk-check-readonly.bat`: diagnóstico lógico inicial del volumen.
- `14-disk-repair-scheduled.bat`: captura `BootExecute` y el dirty bit, solicita
  Autochk mediante `chkntfs /C` más `fsutil dirty set` y vuelve a consultar ambos
  estados. Retorna `3010` **sólo** si la agenda quedó demostrada. No promete una
  reparación concreta, no automatiza `/r`, no evalúa SMART y no recupera datos.
- `15-ram-test-launcher.bat`: agenda una prueba fuera de la sesión normal.
- `16-docker-prereq-check.bat`: verifica compilación de Windows (>= 19041),
  virtualización por firmware (`VT-x`/`AMD-V`), SLAT, RAM, espacio libre, estado
  de `Microsoft-Windows-Subsystem-Linux` / `VirtualMachinePlatform` / Hyper-V,
  WSL2, `winget` y Docker existente. Admite `-DockerBackend WSL2|HyperV`.
- `17-docker-setup.bat`: prepara las características de Windows necesarias para
  Docker (deteniéndose con `3010` si se requiere reiniciar antes de continuar),
  configura WSL 2 por defecto e instala Docker Desktop mediante `winget`. Con
  `-PrepareOnly` deja el sistema listo sin instalar Docker todavía.
- `10-defender-scan.bat`: análisis con el motor de Microsoft Defender instalado.

### Red y servicios

- `08-network-repair.bat`: diferencia enlace, direccionamiento, gateway, DNS,
  salida a Internet y resolución por nombre antes de reparar; genera una carpeta
  única `network-AAAAMMDD-HHmmss-PID[_N]` por ejecución. Sus pruebas usan
  destinos externos predeterminados; revisalos o reemplazalos en redes reguladas.
- `09-windows-update-repair.bat`: interviene servicios y cachés de Windows
  Update como una transacción: exige estados estables, conserva backups e intenta
  restaurar servicios y cachés ante fallos. Un backup o intento previo sin
  resolver bloquea otra ejecución (`2`); no corrige fallas de políticas o
  servidores.

### Mantenimiento

- `11-temp-clean-safe.bat`: obtiene `LocalApplicationData\Temp` mediante el Known
  Folder de Windows y, desde un proceso **no elevado**, elimina únicamente
  archivos **directos** `.tmp` o `.temp` con más de 24 horas. Nunca confía en
  `%TEMP%`, no toca Windows Temp, no desciende en subdirectorios y se omite con
  código `4` si se invoca desde una consola elevada.
- `99-full-safe-repair.bat`: primero reúne SystemInfo, HealthReport y EVTX;
  después diagnostica disco, SFC y DISM. Sólo habilita escrituras si CHKDSK
  terminó `Clean` (`0`) y repara **cada componente por separado** cuando su
  diagnóstico específico es `Repairable`: DISM exige ScanHealth reparable y
  una postcondición ScanHealth `Clean`; SFC sólo ejecuta ScanNow cuando
  VerifyOnly es reparable. Si DISM era el único componente dañado, vuelve a
  verificar SFC y recién lo repara si aparece evidencia nueva. Cualquier
  advertencia de filesystem, evidencia contradictoria, `Unknown` o `Unrepaired`
  bloquea la escritura correspondiente, incluso con `-Force`.

Los dos BAT de la raíz se conservan únicamente por compatibilidad y muestran su
condición deprecada. Las nuevas automatizaciones deben invocar los scripts
numerados de `Scripts\`; los wrappers heredados ya no ejecutan comandos
destructivos directos.

## Flujo recomendado por síntoma

### Sin conectividad, cortes o “Internet lento”

1. Confirmá alcance: un equipo, varios equipos, una aplicación o todo el sitio.
2. Preservá acceso remoto, VPN, proxy, DNS corporativo e IP fija.
3. Ejecutá `08-network-repair.bat -DiagnoseOnly` y revisá el diagnóstico.
   Repetí con `-Repair` sólo si la acción propuesta corresponde al hallazgo.
   Si conviven varias rutas, repetí con `-InterfaceAlias "alias exacto"`.
4. Corregí primero enlace/Wi‑Fi/cable; después IP/gateway; luego DNS; por último
   aplicación, proxy, VPN o seguridad.
5. Aplicá un reset sólo si la evidencia lo justifica, desde una sesión local y
   con una forma de recuperación. Ver la
   [estrategia por capas](docs/NETWORK-TROUBLESHOOTING.md).

### Lentitud o inestabilidad general

1. `01-system-info.bat`
2. `02-health-report.bat`
3. `03-disk-check-readonly.bat`
4. `12-startup-diagnostics.bat`
5. `10-defender-scan.bat`, si Defender es el producto activo y la política lo
   permite.
6. Recién entonces elegí integridad de Windows, almacenamiento, memoria,
   temperatura o aplicaciones según la evidencia.

### Errores de Windows o archivos dañados

1. `04-sfc-verify.bat` y `05-dism-scan.bat`.
2. Si el outcome es `Repairable`, ejecutá `07-dism-restorehealth.bat`.
3. Continuá con `06-sfc-repair.bat` sólo después de una postcondición DISM
   positiva.
4. `Unknown`, `Unrepaired` y `Unrepairable` requieren revisar logs y cambiar la
   estrategia; NUNCA significan “limpio”.
5. Si aparece `3010`, reiniciá y verificá en una sesión nueva. Aun con
   postcondiciones `Clean`, comprobá el síntoma original.

### Fallas de Windows Update

1. Verificá fecha/hora, espacio, red, proxy/VPN y el código de error.
2. Recolectá sistema y eventos con `01-system-info.bat` y
   `13-eventlog-export.bat`.
3. Usá `09-windows-update-repair.bat` sólo si el patrón apunta a servicios o
   caché local.
4. Después de un éxito, verificá Windows Update y resolvé los backups preservados
   antes de repetir la acción. Un mutex global impide dos transacciones
   simultáneas; si hubo rollback incompleto, no sigas reparando.
5. Si persiste, analizá CBS/DISM/Windows Update, políticas, WSUS o servicio
   externo antes de repetir resets.

### Pantallazo azul, reinicio o sospecha de hardware

1. Preservá dumps y eventos; no limpies temporales todavía.
2. Ejecutá `01-system-info.bat` y `13-eventlog-export.bat`.
3. Revisá almacenamiento antes de ejecutar reparaciones intensivas.
4. Usá `15-ram-test-launcher.bat` dentro de una ventana que permita reiniciar.
5. Correlacioná códigos de detención, controladores, firmware, temperatura y
   cambios recientes. Los scripts no reemplazan diagnóstico físico.

## Códigos de salida

Los scripts devuelven un código al proceso que los invoca. Para verlo al
terminar desde `cmd.exe`:

```bat
Scripts\04-sfc-verify.bat
echo ExitCode=%ERRORLEVEL%
```

Contrato de los scripts core:

| Código | Significado |
|---:|---|
| `0` | El flujo terminó con evidencia positiva suficiente para su postcondición. |
| `1` | Falló al menos una operación requerida. |
| `2` | Parámetro, acción o requisito inválido/no disponible. |
| `3` | El operador canceló el flujo, incluido rechazar el diálogo UAC. |
| `4` | Resultado parcial, reparable o no concluyente; revisar outcomes y evidencia. |
| `5` | La acción requiere elevación o Windows no pudo iniciarla. |
| `3010` | La acción confirmó una condición que requiere reiniciar para completar o verificar. |

Un `0` significa **ejecución correcta del procedimiento**, no “equipo reparado”.
Los comandos nativos (SFC, DISM, CHKDSK, `netsh`, etc.) tienen semánticas
propias y su salida textual sigue siendo evidencia necesaria. Para
automatizaciones, no descartes la salida estándar ni la de error. Las acciones
disruptivas piden confirmación; `-Force` existe en el motor PowerShell core sólo
para automatización explícita dentro de una ventana y un plan de recuperación
aprobados.

Para SFC y DISM, `manifest.json` y `summary.txt` incluyen un outcome semántico:

| Outcome | Decisión operativa |
|---|---|
| `Clean` | Evidencia reconocida de ausencia de corrupción en esa comprobación. |
| `Repairable` | Corrupción identificada como reparable; normalmente retorna `4`. |
| `Repaired` | La herramienta informó reparación; todavía se exige postcondición o reinicio. |
| `Unrepaired` | No se reparó completamente; retorna parcial y requiere intervención. |
| `Unrepairable` | Condición declarada no reparable por esa herramienta; falla. |
| `Unknown` | Salida no reconocida o insuficiente; jamás se convierte en éxito. |
| `Failed` | La operación no pudo ejecutarse o falló. |

`08-network-repair.bat` y `PowerShell\Repair-NetworkStack.ps1` usan un contrato
más expresivo:

| Código | Estado de red |
|---:|---|
| `0` | Diagnóstico sano o reparación verificada sin degradaciones detectadas. |
| `10` | Operativo con degradación o pruebas globales no atribuibles al scope. |
| `20` | Diagnóstico negativo o falla de red no resuelta. |
| `21` | Se guardó el diagnóstico, pero la remediación solicitada requiere administrador. |
| `22` | El usuario declinó una acción disruptiva. |
| `23` | DHCP, Winsock o TCP/IP informó éxito con reinicio; estado `VerificationPendingRestart`. |
| `30` | Error interno del script o precondición técnica incumplida. |

Los códigos `10`, `20` y `23` no son intercambiables: una red degradada, una
falla vigente y una verificación pendiente por reinicio requieren decisiones
operativas distintas. Con `23`, la medición posterior es sólo informativa: la
verificación definitiva exige reiniciar y repetir `-DiagnoseOnly`.

> [!NOTE]
> `-NonInteractive` es deliberadamente distinto en ambos motores. En red es un
> modo de reparación **sólo conservadora**. En el motor core evita UAC y prompts,
> pero no autoriza una acción que requiera confirmación; para automatizar esa
> acción hace falta `-Force` explícito y privilegios ya disponibles.

## Logs, privacidad y soporte

Los archivos bajo `logs\` pueden contener nombre del equipo y usuario, números
de serie, direcciones IP/MAC, adaptadores, rutas, sufijos DNS, software,
procesos, eventos y otros datos internos. Por eso:

- `logs\` está excluida de Git salvo por `logs\.gitkeep`;
- cada ejecución core crea
  `logs\sessions\<timestamp>_<Action>_<id>\`, sin sobrescribir otra sesión;
- la sesión incluye `manifest.json`, `summary.txt`, `session.log` y archivos de
  salida/error por paso;
- los exportadores JSON conservan valores `null`, colecciones y estructura de
  forma válida; el manifiesto se reemplaza atómicamente;
- red elimina credenciales, path, query y fragmentos de URLs/proxy/PAC antes de
  persistirlos, pero host, puerto, IP, alias y metadatos siguen siendo sensibles;
- cada técnico debe revisar y redactar la información antes de compartirla;
- los EVTX se deben abrir o exportar en un entorno confiable;
- no publiques logs en issues, chats o repositorios públicos sin autorización;
- `.gitignore` no impide que OneDrive, otro agente de sincronización o un backup
  copie la carpeta: validá también la política del directorio local;
- conservá evidencia de “antes” y “después” según la política del cliente y
  eliminála de forma segura cuando venza su retención.

Si esos archivos ya habían sido versionados, agregar `.gitignore` no borra el
historial previo: un responsable del repositorio debe evaluar su purga y la
rotación de cualquier dato expuesto.

## Validación estática

Antes de distribuir cambios, ejecutá con **Windows PowerShell 5.1**:

```powershell
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\Tests\Test-ToolkitStatic.ps1
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\Tests\Test-ToolkitBehavior.ps1
```

El primer validador revisa parser, encoding, 22 BAT, cobertura de las 17 acciones
core, invariantes de seguridad, enlaces locales y el índice de `logs`. El segundo
extrae por AST las funciones de reparación y usa dobles en memoria para verificar
las ramas “sólo SFC”, “sólo DISM”, “ambos”, evidencia contradictoria, reinicio
pendiente y flujos `DockerCheck`/`DockerSetup`. Ninguno importa el dispatcher completo ni ejecuta SFC, DISM, CHKDSK o
reparaciones sobre el equipo.

## Limitaciones

- El toolkit no mide por sí solo la capacidad contratada al ISP ni corrige
  saturación fuera del equipo.
- No repara cableado, radiofrecuencia, router, switch, almacenamiento o memoria
  físicamente defectuosos.
- No reemplaza procedimientos del fabricante, backups, gestión MDM/GPO, EDR,
  herramientas RMM ni una ventana de cambio aprobada.
- Una reparación puede quedar bloqueada por cifrado, políticas, antivirus de
  terceros, servicios deshabilitados, componentes removidos o una fuente DISM
  incompatible.
- Los resultados son evidencia técnica que debe correlacionarse con el síntoma;
  no constituyen una garantía de disponibilidad ni de rendimiento.

## Documentación

- [Guía de diagnóstico y reparación de red](docs/NETWORK-TROUBLESHOOTING.md)
- [Seguridad, respaldo, privacidad y escalamiento](docs/SAFETY.md)
- [Arquitectura y criterios de diseño](docs/ARCHITECTURE.md)
- [Índice breve para ejecución desde `Scripts`](Scripts/Guia.md)

## Contribuciones

Antes de modificar un script:

1. conservá la separación entre diagnóstico y reparación;
2. validá privilegios y precondiciones;
3. propagá códigos de salida reales;
4. registrá cada cambio y nunca sobrescribas evidencia sin avisar;
5. pedí confirmación para acciones disruptivas;
6. mantené compatibilidad con Windows 10/11 y PowerShell 5.1;
7. actualizá la matriz de riesgo y la documentación asociada.
