# Guía rápida de Scripts

Esta carpeta contiene los puntos de entrada del toolkit. La documentación
canónica está en el [`README`](../README.md); no se duplica acá para evitar que
las instrucciones y el código evolucionen por separado.

`_run-toolkit.bat` y `00-admin-check.bat` son helpers internos/de compatibilidad;
no son acciones de soporte para ejecutar directamente.

## Antes de ejecutar

1. Guardá el trabajo del usuario.
2. Leé la [guía de seguridad](../docs/SAFETY.md).
3. Abrí una consola elevada cuando la
   [matriz operativa](../README.md#matriz-operativa) lo indique.
4. Ejecutá primero diagnóstico y sólo después la reparación justificada.
5. Revisá `..\logs\` y el código de salida.

Los scripts core guardan cada ejecución en una carpeta independiente bajo
`..\logs\sessions\`; consultá `summary.txt` y `manifest.json` antes del log
detallado. El código `3010` indica que la acción confirmó una condición que
requiere reiniciar para completar o verificar; no demuestra que el síntoma haya
quedado resuelto.

Los BAT pausan sólo cuando se abren sin argumentos. Si reciben argumentos no
pausan, para no bloquear automatizaciones; `TECNICOPC_NO_PAUSE=1` deshabilita la
pausa incluso en uso manual. `00-admin-check.bat` devuelve `5` si el proceso no
está elevado.

## Atajos

- Red: [`08-network-repair.bat -DiagnoseOnly`](08-network-repair.bat) y
  [estrategia por capas](../docs/NETWORK-TROUBLESHOOTING.md). Para aislar una
  interfaz local usá `-InterfaceAlias "alias exacto"`; las pruebas externas
  siguen siendo globales y el resultado queda como máximo `Degraded` (`10`).
- Integridad de Windows: `04` → `05` →, sólo con outcome `Repairable`, `07` →
  postcondición → `06` → postcondición. Las acciones directas `06` y `07`
  repiten su propio prediagnóstico y no escriben si el estado ya es `Clean` o
  queda inconcluso. `Unknown`, `Unrepaired` y `Unrepairable` nunca significan
  “limpio”. En `99`, cualquier resultado CHKDSK distinto de `Clean` (`0`)
  bloquea DISM/SFC con escritura. Con disco sano, `99` repara sólo el componente
  cuyo diagnóstico individual sea `Repairable`: omite DISM si ScanHealth está
  `Clean`, omite SFC si VerifyOnly está `Clean` y, tras reparar únicamente DISM,
  vuelve a verificar SFC antes de decidir ScanNow. Un `3010` en cualquier
  diagnóstico, reparación o postcondición detiene la secuencia hasta reiniciar.
- Disco: empezar con `03`; usar `14` sólo con respaldo y ventana de reinicio.
  La acción verifica `BootExecute` y dirty bit y devuelve `3010` únicamente si
  Autochk quedó efectivamente agendado; no promete `/f` ni automatiza `/r`.
- Windows Update: `09` usa una transacción serializada por mutex global y
  bloquea una nueva corrida si otra instancia está activa o quedan backups o un
  `TecnicoPcFailedAttempt` por resolver.
- Temporales: `11` obtiene exactamente `LocalApplicationData\Temp` mediante el
  Known Folder del usuario actual y sólo funciona sin elevación. Considera
  `.tmp`/`.temp` directos con más de 24 horas, no usa `%TEMP%`, no toca Windows
  Temp ni recorre subdirectorios; desde una consola elevada se omite con `4`.
- Evidencia: `01`, `12` y `13`.
- Docker y WSL2: `16` para diagnosticar prerrequisitos (`VT-x`/BIOS, WSL2, RAM, disco) y `17` (con `-PrepareOnly` para preparar ahora e instalar Docker Desktop en el futuro, o sin bandera para instalar tras reiniciar).

Los BAT `..\check disk completo.bat` y `..\SFC-completo.bat` son wrappers
deprecados para compatibilidad. En procedimientos nuevos usá siempre las
acciones numeradas de esta carpeta.

No ejecutes una reparación general como primera respuesta a un síntoma. Un
procedimiento profesional registra la línea base, identifica la capa que falla,
aplica el cambio mínimo y vuelve a medir.
