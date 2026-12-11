# Arquitectura y criterios de diseño

## Objetivo

TecnicoPc es un toolkit operativo, no un “optimizador”. La arquitectura busca
que cada intervención sea:

- **dirigida por síntomas**;
- **auditable**, con evidencia antes/después;
- **segura por defecto**;
- **escalonada**, con acciones disruptivas explícitas;
- **compatible** con Windows 10/11 y PowerShell 5.1;
- **usable** por doble clic o consola, sin ocultar códigos de salida.

## Componentes

```text
TecnicoPc/
├── README.md                 # manual operativo canónico
├── docs/                     # estrategia, seguridad y arquitectura
├── PowerShell/
│   ├── Invoke-SupportToolkit.ps1 # dispatcher de acciones core
│   ├── SupportToolkit.Common.ps1 # infraestructura compartida
│   └── Repair-NetworkStack.ps1   # diagnóstico y reparación por capas
├── Scripts/
│   ├── _run-toolkit.bat      # lanzador compartido de acciones core
│   ├── 00-admin-check.bat    # helper compatible de chequeo manual
│   ├── 01..17-*.bat          # operaciones específicas (incluye Docker)
│   ├── 99-full-safe-repair.bat
│   └── Guia.md               # índice breve hacia documentación canónica
├── Tests/
│   ├── Test-ToolkitStatic.ps1   # contratos estáticos, sin ejecutar acciones
│   └── Test-ToolkitBehavior.ps1 # ramas core con mocks, sin herramientas nativas
└── logs/
    └── .gitkeep              # conserva el directorio; datos reales ignorados
```

Los archivos `.bat` funcionan como puntos de entrada familiares para soporte
Windows. PowerShell se utiliza cuando se necesitan objetos, CIM, validaciones o
control de errores que serían frágiles en CMD. La lógica debe seguir funcionando
con Windows PowerShell 5.1; no se deben introducir dependencias de PowerShell 7
sin una alternativa explícita.

Los BAT numerados definen `TECNICOPC_ACTION`, hacen tail-call a
[`Scripts/_run-toolkit.bat`](../Scripts/_run-toolkit.bat) y preservan su código
de salida. Ese lanzador común delega a
[`PowerShell/Invoke-SupportToolkit.ps1`](../PowerShell/Invoke-SupportToolkit.ps1)
mediante `-Action <nombre>`; ese dispatcher carga
[`SupportToolkit.Common.ps1`](../PowerShell/SupportToolkit.Common.ps1). El motor
expone `-Force`, `-NonInteractive` y `-LogRoot <ruta>` para invocaciones directas
controladas. Los lanzadores no fuerzan esas opciones: preservan interacción,
ruta de logs y políticas seguras por defecto.

Los wrappers usan `DisableDelayedExpansion` y reenvían argumentos una sola vez,
para no reinterpretar rutas con caracteres especiales. El lanzador pausa sólo
cuando fue abierto sin argumentos; cualquier invocación con argumentos se trata
como automatización y `TECNICOPC_NO_PAUSE=1` también deshabilita la pausa. El
helper `00-admin-check.bat` usa el mismo contrato y devuelve `5` si falta
elevación.

[`Tests/Test-ToolkitStatic.ps1`](../Tests/Test-ToolkitStatic.ps1) se ejecuta con
Windows PowerShell 5.1 y verifica parser, BOM/CRLF, wrappers, allowlists,
salvaguardas AST, enlaces y exclusión de logs.
[`Tests/Test-ToolkitBehavior.ps1`](../Tests/Test-ToolkitBehavior.ps1) extrae las
funciones core por AST y reemplaza todas sus dependencias por mocks para probar
el plan mínimo de FullSafe y el gate directo de DISM. Ninguno carga el dispatcher
completo ni ejecuta diagnósticos o reparaciones; juntos forman el gate
reproducible previo a distribuir una versión.

En el dispatcher core, `-NonInteractive` evita elevación UAC y respuestas
implícitas; no acepta una confirmación por el operador. En el motor de red, en
cambio, `-NonInteractive` selecciona el flujo conservador y excluye resets. La
distinción debe conservarse para no convertir “sin prompts” en “consentimiento”.

## Contrato de un script

Cada operación debería seguir esta secuencia:

1. **Inicializar:** resolver rutas desde la ubicación del script, no desde el
   directorio actual.
2. **Validar:** versión/plataforma, privilegios, herramientas y precondiciones.
3. **Advertir:** explicar impacto y solicitar confirmación para cambios
   disruptivos.
4. **Capturar línea base:** conservar configuración y pruebas relevantes.
5. **Ejecutar:** aplicar una operación acotada; no encadenar resets sin medir.
6. **Verificar:** repetir la prueba de aceptación.
7. **Registrar:** salida estándar, errores, timestamps y resumen.
8. **Retornar:** usar el contrato común: `0` postcondición positiva, `1` fallo,
   `2` entrada o requisito inválido, `3` cancelado, `4` parcial/no concluyente,
   `5` elevación realmente requerida o imposible y `3010` condición que exige
   reiniciar para completar o verificar. Rechazar el diálogo UAC es cancelación
   explícita (`3`), no una falla de privilegios.

El éxito técnico del wrapper no equivale a resolución del incidente. Por
ejemplo, `ipconfig /flushdns` puede ejecutarse correctamente aunque el servidor
DNS siga inaccesible.

### Outcomes y postcondiciones

SFC y DISM se traducen a estados semánticos: `Clean`, `Repairable`, `Repaired`,
`Unrepaired`, `Unrepairable`, `Unknown` y `Failed`. El código nativo y el texto
reconocido forman parte de la evidencia; una salida localizada o no reconocida
queda `Unknown`, nunca éxito. Las acciones de reparación vuelven a ejecutar una
comprobación y sólo `Clean`/`Repaired` sostienen un `0`. Un código nativo `3010`
domina aunque el parser textual quede inconcluso: se registra
`VerificationPendingRestart`, nunca una postcondición positiva fabricada.

`FullSafeRepair` reúne primero inventario, salud y EVTX, y después diagnostica
CHKDSK, SFC y DISM. Sólo escribe cuando CHKDSK terminó `Clean` (`0`) y decide cada
componente con su evidencia específica: ScanHealth `Repairable` habilita DISM;
VerifyOnly `Repairable` habilita SFC. Cada componente modificado exige una
postcondición `Clean`. Si sólo DISM necesitaba reparación, SFC se vuelve a
verificar y ScanNow se habilita únicamente si aparece evidencia `Repairable`.
Una contradicción CheckHealth/ScanHealth o cualquier advertencia de filesystem
bloquea esa reparación. `-Force` puede omitir la confirmación de un cambio ya
justificado, pero no fabrica evidencia ni habilita reparaciones frente a
`Unknown` o `Unrepaired`.

## Rutas y portabilidad

- Usar `%~dp0` para ubicar archivos junto al lanzador.
- No asumir `C:\Windows` ni confiar en `SystemRoot`, `SystemDrive` o `PATH`
  heredados para binarios privilegiados. Los BAT limpian `__APPDIR__` y usan la
  variable dinámica de `cmd.exe` para reconstruir un entorno canónico antes de
  lanzar el motor; PowerShell obtiene Windows/System32 mediante APIs de
  `System.Environment` y deriva el volumen desde el Known Folder.
- Encerrar rutas entre comillas.
- Crear directorios de salida de forma idempotente.
- No depender de respuestas localizadas como `echo S | comando`.
- Evitar WMIC: está deprecado en Windows; usar CIM desde PowerShell cuando se
  requiera inventario estructurado. Referencia:
  [características de Windows en desuso](https://learn.microsoft.com/en-us/windows/whats-new/deprecated-features).

## Errores y códigos de salida

- Capturar el código inmediatamente después del comando que interesa.
- No imprimir “completado” si una operación crítica falló.
- Distinguir advertencias (resultado parcial) de errores (flujo incumplido).
- Propagar el resultado al llamador con `exit /b` o `exit` según corresponda.
- Si una acción requiere privilegios, solicitar UAC automáticamente y preservar
  el código del proceso elevado.
- No usar redirecciones que oculten toda la evidencia de error.
- En flujos múltiples, emitir un resumen por paso y un resultado global no cero
  si falló cualquier paso requerido.

## Logs

Los datos generados son artefactos de ejecución, no código fuente:

- `logs/.gitkeep` es el único archivo del directorio que se versiona;
- cada ejecución core crea
  `logs/sessions/<timestamp>_<Action>_<id>/`, sin colisiones ni sobrescritura;
- `manifest.json` identifica la ejecución, `summary.txt` resume el resultado,
  `session.log` conserva la cronología y cada paso separa stdout/stderr;
- el exportador conserva `null`, arrays y colecciones como JSON válido y escribe
  el manifiesto mediante archivo temporal + reemplazo, para no dejar estructuras
  parciales ante una interrupción;
- el log debe incluir fecha/hora, acción, código y salida útil;
- nunca registrar secretos deliberadamente;
- la documentación de privacidad está en [SAFETY.md](SAFETY.md).

## Idempotencia y reversibilidad

Una segunda ejecución debe reconocer el estado existente. Renombrar una caché a
un nombre fijo, exportar sobre un EVTX existente o reiniciar servicios sin
recordar su estado previo son patrones frágiles. Preferir:

- destinos únicos o reemplazo explícito y documentado;
- `try/finally` en PowerShell para restaurar servicios;
- captura del estado anterior;
- operación por adaptador/servicio afectado, no global;
- verificación antes de afirmar un cambio.

Tres acciones aplican invariantes adicionales:

- **TempCleanSafe:** obtiene el Known Folder exacto
  `LocalApplicationData\Temp`, sólo opera sin elevación y jamás confía en
  `%TEMP%` ni toca Windows Temp. Exige coincidencia canónica, unidad `Fixed` y
  ausencia de reparse points; elimina únicamente `.tmp`/`.temp` directos y
  antiguos, sin recursión. Una invocación elevada se omite con `4`.
- **DiskRepairScheduled:** captura `BootExecute` y dirty bit, solicita Autochk y
  verifica ambas postcondiciones. Sólo retorna `3010` si la agenda es efectiva;
  no promete `/f` ni automatiza `/r`. Si el dirty bit queda activo o incierto,
  no intenta una reversión potencialmente dañina.
- **WindowsUpdateRepair:** mantiene un mutex global desde antes del preflight
  hasta terminar el `finally`; otra instancia activa retorna `2`. También
  bloquea una nueva transacción cuando existen
  `TecnicoPcBackup-*`/`TecnicoPcFailedAttempt-*`, registra estados estables,
  renombra cachés e intenta restaurar cachés/servicios en rollback. Una caché
  recreada se preserva como `FailedAttempt` antes de recuperar el original.

Las acciones disruptivas requieren confirmación por defecto. El switch `-Force`
es un mecanismo para automatización deliberada, no un modo “más rápido”: quien
lo use debe haber resuelto previamente autorización, respaldo, acceso alternativo
y verificación posterior.

## Política de red

`08-network-repair.bat` debe diagnosticar por capas y exponer una escalera de
intervención. No debe aplicar automáticamente DNS público, MTU, ajustes globales
de TCP, desactivación de offloads ni reset de firewall. La justificación técnica
y los criterios de escalamiento están en
[NETWORK-TROUBLESHOOTING.md](NETWORK-TROUBLESHOOTING.md).

El BAT es un adaptador fino: valida la disponibilidad del motor, reenvía los
argumentos y preserva su código de salida.
[`Repair-NetworkStack.ps1`](../PowerShell/Repair-NetworkStack.ps1) implementa los
modos mutuamente excluyentes `-DiagnoseOnly`, `-Repair` y `-NonInteractive`. Los
logs usan nombres únicos para no destruir la línea base de otra ejecución.

`-InterfaceAlias` aplica un scope exacto sólo a las capas locales. Como Windows
PowerShell 5.1 no permite vincular de manera portátil DNS/TCP/HTTPS a esa
interfaz, esas pruebas quedan globales, se registra
`GlobalConnectivityTestsBound=false` y el resultado acotado no supera
`Degraded`. El diagnóstico reconoce IPv6 funcional sin IPv4 como `IPv6Only`;
una conectividad global que no puede atribuirse a IPv6 concreto también queda
degradada.

Las remediaciones están habilitadas por causa, no por una lista ciega: flush DNS
sólo en `-Repair` con clasificación DNS y `SI`; `-NonInteractive` se limita a
DHCP o vecinos fallidos; reinicio de adaptadores usa una allowlist de causas y
elección física explícita; reset de pila exige `LocalStack` tanto al inicio como
al final. TCP/IP opera fail-closed ante consultas incompletas, IP/DNS manual o
rutas persistentes, crea backup + referencia manual y vuelve a comprobar justo
antes del cambio. DHCP/Winsock/TCP que requieren reinicio retornan `23` y
`VerificationPendingRestart`; no se afirma una postcondición hasta reiniciar y
repetir `-DiagnoseOnly`. Una sesión remota conocida o una detección remota
incompleta bloquea toda acción disruptiva, sin override. El reinicio selectivo
retorna un outcome por GUID y una postcondición habilitada fallida gobierna el
código global aunque otra NIC funcione. Rutas default on-link se conservan como
evidencia inconclusa, un HTTP `407` se modela como autenticación de proxy y un
`5xx` como error del servicio remoto con transporte observado; ninguno habilita
un reset local ciego.

## Evolución segura

Al agregar una operación:

1. definí el síntoma y la evidencia que la justifican;
2. asigná clase de riesgo, elevación y reinicio;
3. implementá cancelación segura y código de salida;
4. probá rutas con espacios y ejecución desde otro directorio;
5. verificá Windows 10/11 y PowerShell 5.1;
6. actualizá README y documentación;
7. evitá incluir datos reales de clientes en fixtures o commits.
