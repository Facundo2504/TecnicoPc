# Seguridad, respaldo y alcance operativo

Los scripts de soporte cambian el estado de un equipo real. “Automático” no
significa “sin riesgo”: el operador sigue siendo responsable de validar el
síntoma, el contexto y la ventana de intervención.

## Clasificación de acciones

### Diagnóstico

Observa o exporta información sin buscar modificar configuración. Sigue
existiendo carga de CPU, disco o red; en hardware degradado hasta una lectura
intensiva puede precipitar una falla.

### Reparación conservadora

Modifica un componente acotado con efecto conocido, por ejemplo reparar el
almacén de Windows o limpiar una caché. Debe existir evidencia previa y una
verificación posterior.

### Reparación disruptiva

Detiene servicios, libera una concesión, restablece una pila o invalida estado.
Puede cortar una sesión remota, afectar VPN/proxy/IP fija o requerir reinicio.

### Acción avanzada

Opera fuera de la sesión normal, realiza una exploración prolongada o aumenta
el riesgo para datos y disponibilidad. Requiere respaldo verificado, ventana de
mantenimiento y criterio técnico.

## Checklist previo

- [ ] Identifiqué al usuario, el activo, el síntoma y el alcance.
- [ ] Registré fecha/hora, mensaje exacto y cambios recientes.
- [ ] Guardé el trabajo y confirmé una ventana de interrupción.
- [ ] Verifiqué backup o recuperación cuando hay riesgo para datos.
- [ ] Sé si el equipo usa BitLocker y dónde está la clave de recuperación.
- [ ] Registré IP fija, DNS, proxy, VPN, Wi‑Fi, rutas y políticas relevantes.
- [ ] Tengo un método alternativo si se pierde la sesión remota.
- [ ] Confirmé alimentación estable para operaciones largas.
- [ ] Elegí el script por evidencia, no por conveniencia.

## Señales para detenerse

No ejecutes CHKDSK intensivo, limpieza ni una secuencia general si observás:

- ruidos mecánicos, desconexiones del disco o errores SMART/NVMe críticos;
- I/O extremadamente lento, archivos que desaparecen o volumen que se desmonta;
- olor, temperatura anormal, daño eléctrico o alimentación inestable;
- datos irremplazables sin backup;
- cifrado o credenciales de recuperación desconocidas;
- un único acceso remoto que depende de la red que se pretende resetear.

En esos casos, priorizá aislamiento, copia o imagen forense según el contexto,
reemplazo de hardware y escalamiento. CHKDSK corrige estructuras lógicas; **no
repara un dispositivo físicamente defectuoso** y puede dificultar recuperación
posterior al modificar metadatos.

## Sesiones remotas y equipos administrados

- No liberes DHCP ni reinicies adaptadores sin una vía de retorno.
- No restablezcas Winsock/TCP-IP, firewall o red completa sin aprobación.
- No cambies DNS, proxy, certificados, perfil de red o rutas para “probar” sin
  registrar valores anteriores.
- En dominio, MDM, RMM o EDR, verificá política efectiva y responsable del
  servicio; una GPO puede revertir o reintroducir el estado.
- Coordiná presencia local para reinicios, BitLocker o pruebas de memoria.
- No uses `-Force` para evitar una conversación incómoda: reservá ese switch para
  automatizaciones aprobadas que ya tengan alcance, reversión y verificación.

El motor de red bloquea reinicios de adaptador y resets de pila tanto si detecta
una sesión remota activa como si no puede completar esa detección. No ofrece un
override remoto: la etapa requiere presencia local o una vía de recuperación
independiente.

## Almacenamiento y reparaciones largas

Antes de DISM, SFC, CHKDSK, Defender completo o diagnóstico de memoria:

1. confirmá alimentación estable y espacio disponible;
2. no interrumpas el proceso salvo riesgo físico inmediato;
3. registrá hora de inicio y código de salida;
4. conservá el log completo;
5. verificá después el síntoma original, no sólo el mensaje del comando.

La acción `14-disk-repair-scheduled.bat` **no promete programar `/f`**. Captura
`BootExecute` y el dirty bit del volumen, solicita Autochk mediante `chkntfs /C`
y `fsutil dirty set`, y vuelve a consultar ambos estados. Sólo devuelve `3010`
si la agenda quedó demostrada por esas dos postcondiciones. Si falla la
verificación y el dirty bit es falso, intenta restaurar `BootExecute`; si el bit
quedó activo o no puede conocerse, no existe una reversión automática segura y
el técnico debe revisar el próximo arranque. El toolkit no automatiza `/r`. Si
un técnico lo evalúa fuera del toolkit, debe considerar que puede tardar horas y
someter a lectura toda la superficie. La duración depende del medio, capacidad,
cantidad de datos y errores; no prometas un tiempo.

SFC y DISM tampoco se consideran sanos por devolver un código nativo aislado.
El motor clasifica `Clean`, `Repairable`, `Repaired`, `Unrepaired`,
`Unrepairable`, `Unknown` o `Failed` y, tras una reparación, ejecuta una
postcondición. `Unknown` y `Unrepaired` quedan como resultado parcial; no deben
presentarse como “reparados”. Las acciones directas diagnostican antes y sólo
escriben con evidencia `Repairable`; `FullSafeRepair` exige además CHKDSK
`Clean` (`0`) antes de cualquier escritura DISM/SFC. Después aplica el cambio
mínimo: DISM sólo con ScanHealth `Repairable`, SFC sólo con VerifyOnly
`Repairable`, y verifica cada componente modificado. Un estado contradictorio
entre CheckHealth y ScanHealth se trata como parcial y no habilita cambios. Si
una herramienta nativa devuelve `3010`, ese requisito de reinicio domina aunque
el outcome textual sea inconcluso: la postcondición queda
`VerificationPendingRestart` hasta una sesión nueva.

## Limpieza temporal y Windows Update

`11-temp-clean-safe.bat` obtiene exactamente el Known Folder
`LocalApplicationData\Temp` del usuario actual y sólo opera desde un proceso
**no elevado**. No confía en `%TEMP%`, no toca Windows Temp y considera
únicamente archivos directos `.tmp`/`.temp` de más de 24 horas. Rechaza una raíz
que no coincida con la ruta canónica, no esté en una unidad `Fixed` o contenga
reparse points; tampoco desciende en subdirectorios. Desde una consola elevada
se omite con código `4`. No es una limpieza general de perfiles ni una
herramienta de liberación máxima de espacio.

`09-windows-update-repair.bat` trata servicios y cachés como una transacción:
adquiere primero un mutex global, acepta sólo estados estables, registra el
estado previo, usa backups únicos y busca restaurar cachés y servicios ante un
fallo. Si otra instancia conserva el mutex, o si encuentra un
`TecnicoPcBackup-*` o `TecnicoPcFailedAttempt-*` previo, bloquea otra ejecución
con código `2`; primero hay que revisar y resolver ese estado. Durante rollback,
una caché recreada por Windows se preserva como `FailedAttempt` antes de reponer
el original. Esto conserva evidencia, pero no garantiza recuperación frente a
políticas, archivos bloqueados o daños externos.

## Privacidad de logs

Los reportes pueden revelar:

- hostname, usuario, dominio y versión del sistema;
- IP, MAC, gateways, DNS, SSID/sufijos y topología;
- hardware y números de serie, software, procesos, comandos de inicio y rutas
  locales;
- eventos con nombres de archivo, cuentas o detalles de aplicaciones.

Reglas mínimas:

1. almacenar sólo lo necesario y por el tiempo autorizado;
2. no adjuntar la carpeta completa sin revisar;
3. redactar identificadores antes de compartir externamente;
4. cifrar el transporte y limitar acceso;
5. no versionar datos reales: Git ignora `logs\` salvo `.gitkeep`;
6. verificar si OneDrive, backups u otros agentes sincronizan igualmente la
   carpeta local; `.gitignore` sólo controla Git;
7. recordar que ignorar un archivo nuevo no elimina copias ya presentes en el
   historial del repositorio.

Cada ejecución core conserva manifest, resumen, cronología y salidas por paso
en una carpeta nueva de `logs\sessions\`. Esa separación evita sobrescrituras,
pero no reemplaza una política de retención ni vuelve anónimos los datos. El
motor de red redacta credenciales y partes sensibles de proxy, PAC y URLs antes
de persistirlos; host, puerto, IP, alias y metadatos todavía pueden identificar
la red.

## Recuperación y reversión

Una acción profesional define antes:

- estado esperado;
- evidencia que habilita el cambio;
- impacto y dependencia afectada;
- copia de la configuración previa;
- método de reversión;
- prueba de aceptación;
- condición de escalamiento.

Si una reparación no cambia la prueba objetiva, no la repitas en bucle. Revertí
cuando corresponda, preservá la evidencia y escalá a la siguiente capa.

## Alcance de responsabilidad

El toolkit ayuda a ejecutar procedimientos locales de Windows. Quedan fuera de
su control hardware, firmware, ISP, radiofrecuencia, cableado, infraestructura,
servicios de terceros y políticas corporativas. El operador debe seguir además
las obligaciones contractuales, regulatorias y de seguridad de su organización.
