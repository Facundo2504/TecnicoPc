# Diagnóstico y reparación profesional de red

Esta guía define la estrategia operativa de `08-network-repair.bat`. Su objetivo
es **reducir el tiempo de aislamiento sin destruir información útil ni
configuraciones válidas**. No promete “optimizar Internet”: primero determina
qué capa falla y después aplica la intervención mínima que corresponda.

## Principios

1. **Definir alcance antes de tocar el equipo.** Un único proceso, un equipo,
   una VLAN, una sede y un proveedor implican responsables distintos.
2. **Medir antes y después.** Sin línea base no hay forma seria de atribuir una
   mejora o detectar una regresión.
3. **Reparar por capas.** No se restablece TCP/IP para un cable desconectado ni
   se cambia DNS para una pérdida de radiofrecuencia.
4. **Preferir cambios acotados y reversibles.** Un reset global es último
   recurso, no mantenimiento preventivo.
5. **Preservar gestión y acceso remoto.** VPN, IP fija, proxy, certificados,
   filtros, Hyper‑V, WSL, contenedores y agentes corporativos forman parte de la
   conectividad.
6. **No confundir conectividad con rendimiento.** Latencia, pérdida, jitter,
   throughput y resolución DNS son métricas diferentes.

## Preflight obligatorio

Antes de ejecutar una reparación, registrá:

- si la sesión es local o remota y cómo se recuperará si se corta;
- Wi‑Fi o Ethernet, adaptador afectado y estado físico del enlace;
- DHCP o configuración estática;
- VPN, proxy, portal cautivo, 802.1X, dominio/Entra ID y DNS corporativo;
- switches virtuales de Hyper‑V/WSL/VMware/VirtualBox;
- si otros equipos o servicios presentan el mismo síntoma;
- hora de inicio, mensaje exacto y cambios recientes;
- autorización para una acción que interrumpa conectividad.

Si no existe acceso alternativo y la sesión depende de la interfaz afectada,
quedate en diagnóstico o coordiná una persona en sitio. **Nunca resetees a
ciegas la red que sostiene tu única sesión remota.**

## Modos de ejecución

El lanzador BAT conserva los argumentos y el código de salida del motor
[`PowerShell\Repair-NetworkStack.ps1`](../PowerShell/Repair-NetworkStack.ps1).

| Modo | Comando | Comportamiento |
|---|---|---|
| Diagnóstico | `Scripts\08-network-repair.bat -DiagnoseOnly` | Recolecta línea base y prueba las capas sin solicitar reparación. Es el modo predeterminado al invocar el PS1 directamente. |
| Reparación interactiva | `Scripts\08-network-repair.bat -Repair` | Diagnostica, aplica acciones conservadoras pertinentes y pide confirmación antes de una acción disruptiva. Es el modo predeterminado al abrir el BAT sin argumentos. |
| Conservador no interactivo | `Scripts\08-network-repair.bat -NonInteractive` | Ejecuta únicamente renovación DHCP o limpieza de vecinos fallidos cuando la causa observada lo habilita. No limpia DNS ni autoriza resets de adaptador, Winsock o TCP/IP. |

Los tres switches son mutuamente excluyentes. Para una primera inspección usá
`-DiagnoseOnly` de forma explícita; eso evita que la diferencia entre ejecutar
el PS1 y abrir el BAT produzca una intervención inesperada. El BAT sólo pausa
si se abre sin argumentos; una invocación explícita no pausa. `-NoPause` o
`TECNICOPC_NO_PAUSE=1` permiten abrir el flujo `-Repair` predeterminado sin pausa
cuando una automatización controlada necesita ese comportamiento.

### Alcance por interfaz y límites de atribución

Para investigar una interfaz concreta, usá su alias **exacto**:

```bat
Scripts\08-network-repair.bat -DiagnoseOnly -InterfaceAlias "Wi-Fi"
```

`-InterfaceAlias` rechaza comodines y caracteres de control. Acota inventario,
direccionamiento, enlace, gateway y remediaciones locales a esa interfaz; no
elige “la más parecida” ni modifica las demás. En Windows PowerShell 5.1 no hay
una forma portátil de obligar a que las pruebas DNS, TCP (directo o por nombre)
y HTTPS usen esa interfaz. Esas pruebas se ejecutan de manera **global**, el
diagnóstico registra `GlobalConnectivityTestsBound=false` y puede haber salido
por otra ruta.

Por ese límite, una ejecución con scope nunca se informa como completamente
sana: aunque las pruebas globales pasen, el máximo es `Degraded` y el código es
`10`. Una prueba global exitosa tampoco oculta APIPA, enlace caído, falta de
gateway u otra degradación en la interfaz elegida.

### Destinos de prueba y política de salida

El diagnóstico genera tráfico de prueba. Por defecto usa:

- IP: `1.1.1.1` y `8.8.8.8` para ICMP y TCP/443 directo;
- DNS/TCP por nombre: `www.microsoft.com` y `example.com`;
- HTTPS: `https://www.microsoft.com/` y `https://example.com/`.

No se configuran esos IP como DNS: son únicamente destinos de observación. En
una red aislada, regulada o con endpoints operativos propios, invocá directamente
`Repair-NetworkStack.ps1` y reemplazá `-IpTargets`, `-DnsTargets` y
`-HttpsTargets` según la política. También se pueden ajustar `-IcmpSamples` y
`-TcpTimeoutMs`; el valor predeterminado es una muestra breve de `6` ICMP. Los
parámetros numéricos se validan dentro del motor (`2..10` y `500..15000` ms) y
una entrada inválida retorna `30` de forma uniforme, incluso al invocar el PS1
directamente. No apuntes pruebas a sistemas de terceros sin autorización.

La falta de respuesta ICMP por sí sola es inconclusa porque puede estar filtrada;
el motor la contrasta con TCP/443, HTTPS y la evidencia de otras capas. Éxitos
parciales entre destinos o protocolos quedan como advertencia: que un target
responda no borra los fallos de los demás.

## Estrategia por capas

### 1. Alcance y estado del adaptador

Preguntas:

- ¿La interfaz está habilitada y con medio conectado?
- ¿Hay señal Wi‑Fi razonable, cable/puerto válido y LEDs de enlace?
- ¿El controlador informa error o desconexiones?
- ¿Sólo falla una aplicación?

Acción: corregir alimentación, modo avión, cable, radio, puerto, SSID,
autenticación o controlador antes de intervenir la pila de Windows. Un comando
no repara un conector, interferencia o firmware defectuoso.

### 2. Direccionamiento local

Evidencia:

- dirección IPv4/IPv6 y prefijo;
- origen DHCP o estático;
- gateway predeterminado;
- lease DHCP y DNS asignado;
- rutas relevantes.

Una IPv4 `169.254.0.0/16` suele indicar que no se obtuvo una concesión DHCP, pero
no demuestra la causa. Hay que revisar alcance DHCP, VLAN, autenticación,
cableado/radio y disponibilidad del servidor. La renovación debe ser dirigida
al adaptador correcto; liberar todas las interfaces indiscriminadamente puede
interrumpir VPN o adaptadores virtuales. `ipconfig` permite seleccionar un
adaptador para `/release` y `/renew`; ver la
[referencia oficial del comando](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/ipconfig).

En una ejecución global, una APIPA de un adaptador virtual sin DHCP ni ruta por
defecto no degrada por sí sola el estado del enlace físico. Si ese adaptador es
el objeto del incidente, acotalo con `-InterfaceAlias`: el scope explícito sí
conserva su evidencia y nunca se oculta detrás de otra interfaz sana.

IPv4 no es un requisito universal. Si existe IPv6 global válido, ruta
predeterminada y las pruebas globales de DNS/HTTPS funcionan, el motor reconoce
el estado funcional `IPv6Only` y marca la capa IPv4 como `NotApplicable`; no
intenta “repararla” agregando IPv4. Si sólo puede demostrar conectividad global
pero no atribuirla a evidencia IPv6 concreta, informa
`GlobalConnectivityWithoutIPv4Evidence` y mantiene `Degraded` en vez de asumir
salud completa.

### 3. Pila y gateway local

Compará, en este orden:

1. loopback/local;
2. dirección propia;
3. gateway configurado;
4. otro host del mismo segmento, si está autorizado.

Si el gateway no responde, no tiene sentido culpar a DNS. Considerá ARP/NDP,
ruta, aislamiento Wi‑Fi, VLAN, firewall del destino y que algunos equipos no
responden ICMP aunque reenvíen tráfico.

Una ruta predeterminada IPv4 on-link (`NextHop 0.0.0.0`), frecuente en VPN/PPP,
se conserva como ruta válida pero no aporta un gateway testeable. Esa capa queda
`Inconclusive`; no se fabrica un falso `GatewayLAN` ni se atribuye una prueba
global a esa interfaz.

### 4. Ruta y salida a Internet

Probá un destino IP conocido o, preferentemente, un endpoint operativo definido
por la organización. Evaluá:

- existencia de ruta por defecto;
- conectividad TCP al puerto necesario, no solamente `ping`;
- pérdida y latencia sostenidas, no una única muestra;
- trazado como pista, recordando que saltos intermedios pueden filtrar ICMP.

Si varios equipos fallan a partir del mismo punto, escalá a red, ISP o servicio
externo con timestamp y evidencia. Repetir resets locales no cambia esa capa.

### 5. Resolución DNS

Separá dos pruebas:

- conectividad hacia un destino por IP;
- resolución del nombre mediante el DNS configurado.

Si funciona por IP pero no por nombre, revisá sufijos, servidor utilizado,
respuesta, split DNS, VPN, DoH/política y caché. Vaciar la caché puede corregir
una entrada local obsoleta, pero **no repara** un servidor DNS inaccesible, una
zona incorrecta ni un bloqueo de red.

Por eso el toolkit no hace un flush preventivo. Sólo lo propone si el
diagnóstico inicial clasifica la causa primaria como `DNS`, el modo es
`-Repair` y el operador escribe exactamente `SI`. `-DiagnoseOnly` no modifica
estado y `-NonInteractive` omite deliberadamente la limpieza, registra la
decisión y retorna la falla para revisión. Tampoco ejecuta registro DNS dinámico
del host: eso no repara la resolución cliente y puede ser impropio en redes
corporativas.

### 6. Aplicación, proxy, seguridad y TLS

Con red e IP operativas, revisá:

- proxy WinHTTP y proxy de usuario/navegador;
- VPN y filtros WFP/EDR/antivirus;
- firewall por perfil y reglas de la aplicación;
- fecha/hora, certificados y negociación TLS;
- puerto del servicio, portal cautivo, credenciales y disponibilidad del
  servidor.

Un navegador que falla no prueba que “no hay Internet”. Contrastá con otra
aplicación o una conexión TCP controlada. Una respuesta HTTP `407` se clasifica
como `ProxyAuthenticationRequired`: hubo transporte hasta el proxy, pero falta
autenticación; no es una prueba HTTPS saludable ni justifica resetear la pila.
Una respuesta `5xx` también demuestra transporte HTTP, pero se clasifica como
`ExternalService`: el endpoint remoto falló y corresponde escalar al servicio,
no resetear la red local.

Los artefactos persistidos redactan credenciales, path, query y fragmento de
URLs, proxy y PAC, y reemplazan valores sensibles de variables de entorno por
descriptores. Conservan esquema, host/puerto cuando corresponde y metadatos para
diagnóstico, por lo que **siguen siendo sensibles** y deben revisarse antes de
compartirlos.

## Árbol de decisión rápido

| Evidencia principal | Foco inmediato | Qué no hacer todavía |
|---|---|---|
| Adaptador deshabilitado o medio desconectado | Energía, cable, radio, puerto, SSID o driver | Resetear TCP/IP o cambiar DNS |
| Dirección APIPA (`169.254/16`) en una red que usa DHCP | Trayecto al DHCP, VLAN, autenticación y lease | Forzar IP al azar |
| Sin IPv4, pero IPv6 global + ruta + DNS/HTTPS funcionan | Estado funcional `IPv6Only`; validar diseño y atribución | Agregar IPv4 o resetear por reflejo |
| IP/prefijo válidos pero sin gateway esperado | Configuración, DHCP, ruta y diseño de segmento | Culpar a una aplicación |
| Gateway inaccesible | Enlace local, ARP/NDP, VLAN, señal y gateway | Vaciar DNS como “solución” |
| Gateway accesible, destino IP externo inaccesible | Ruta, firewall aguas arriba, VPN, ISP o destino | Resetear todos los adaptadores |
| Destino por IP funciona, nombre no resuelve | DNS asignado, zona, split DNS, VPN/DoH y caché | Forzar DNS público |
| DNS e IP funcionan, una aplicación falla | Proxy, puerto, TLS, firewall/regla, credenciales o servicio | Alterar MTU global |
| HTTPS devuelve `407` | Autenticación/política del proxy | Interpretarlo como éxito o resetear TCP/IP |
| HTTPS devuelve `5xx` | Servicio remoto no disponible; transporte observado | Resetear la pila local |
| Cortes sólo por Wi‑Fi | Señal, interferencia, roaming, ahorro de energía y driver | Deshabilitar offloads globalmente |
| Varios equipos fallan simultáneamente | Infraestructura o servicio común | Repetir reparaciones locales |

## Escalera de intervención

| Nivel | Intervención | Cuándo corresponde | Impacto |
|---:|---|---|---|
| 0 | Recolectar línea base y ejecutar pruebas | Siempre | Sin cambio intencional |
| 1 | Acción conservadora dirigida: flush DNS confirmado, renovación de candidatos DHCP o remoción de vecinos fallidos | Sólo cuando la evidencia de esa causa lo habilita | Bajo a moderado; una renovación puede interrumpir esa interfaz |
| 2 | Repetir el diagnóstico completo | Después de la etapa conservadora | Sin cambio intencional |
| 3 | Reiniciar adaptadores físicos seleccionados | Sólo para `AdapterLink`, `DHCP`, `LocalIpConfiguration` o `GatewayLAN`, con elección y `SI` explícitos | Disruptivo; corta temporalmente la interfaz |
| 4 | Restablecer sólo Winsock | `LocalStack` observado al inicio y después de la etapa conservadora, control remoto seguro y texto `WINSOCK` | Disruptivo; requiere reinicio |
| 5 | Restablecer Winsock y TCP/IP | Mismo gating `LocalStack`, controles fail-closed superados, backup válido y texto `RESTABLECER` | Muy disruptivo; puede afectar IP/rutas y requiere reinicio |

Detenete después de cada nivel y volvé a probar la misma condición. Si el
resultado no cambia, registralo; no encadenes acciones sólo para “hacer algo”.
El script no modifica proxy, servidores DNS configurados, firewall, MTU ni
offloads.

El reinicio selectivo identifica cada adaptador por GUID, intenta habilitarlo en
un `finally` y verifica esa postcondición. Si una interfaz seleccionada falla o
no queda confirmada como habilitada, el flujo retorna `20`: la conectividad por
otra NIC no puede convertir una recuperación insegura en éxito.

### Gating por causa

| Causa observada | Máximo que el script puede proponer |
|---|---|
| `DNS` | Flush de caché sólo en `-Repair`, con evidencia y texto `SI`; nunca cambio de servidor DNS |
| `DHCP` | Renovar únicamente interfaces DHCP activas sin IPv4 válida o con APIPA; después, reinicio físico selectivo si persiste |
| `GatewayLAN` | Eliminar sólo vecinos `Incomplete`/`Unreachable`; después, reinicio físico selectivo si persiste |
| `AdapterLink` / `LocalIpConfiguration` | Reinicio de adaptadores físicos elegidos; no reset de pila |
| `LocalStack` sostenido al inicio y al final | Winsock o, si pasa todos los controles, Winsock + TCP/IP |
| `InternetISP`, `HttpsProxy`, `IPv6Only` o conectividad global no atribuible | Evidencia y escalamiento; ninguna reparación local automática |

`-NonInteractive` es todavía más estricto: sólo admite candidatos DHCP o
vecinos fallidos de gateway. Si la causa es DNS, deja constancia de que omitió
el flush y devuelve `20`; no convierte la ausencia de prompts en autorización.
Si una renovación DHCP devuelve el valor nativo `1`, Windows informa éxito con
reinicio: el flujo se detiene, devuelve `23` y no ejecuta niveles posteriores.

### Protección fail-closed del reset TCP/IP

Antes de ofrecer TCP/IP, el motor consulta todas las interfaces IPv4 no DHCP,
DNS manuales en el Registro y rutas IPv4 persistentes. Si alguna consulta falla
o aparece configuración protegida, **bloquea** TCP/IP y como máximo permite
Winsock. Tanto una sesión remota/administración activa conocida como una
detección remota incompleta bloquean acciones disruptivas. No hay override:
reinicio de adaptador o reset de pila exige presencia local/recuperación
independiente.

Si el control es seguro, crea `tcpip-reset-backup.json` y
`tcpip-restore-reference.txt` en la sesión. El segundo archivo contiene sólo una
referencia comentada para que un técnico valide y reconstruya manualmente la
configuración; **no es un script de restauración automática**. La protección se
vuelve a evaluar después del backup y justo antes del reset. Un cambio o error
en cualquiera de esas comprobaciones bloquea TCP/IP. Aun con backup, un reset
no garantiza recuperación de VPN, filtros, rutas o políticas externas.

El “Restablecimiento de red” completo de la interfaz de Windows tampoco está
automatizado. Si un técnico lo evalúa fuera del toolkit, es un último recurso
con presencia local y plan de recuperación.
Microsoft también presenta el restablecimiento de red como **último paso** y
advierte que puede requerir reinstalar software de VPN o conmutadores virtuales:
[Ethernet](https://support.microsoft.com/en-US/Windows/Experience/Connectivity-Networking/fix-ethernet-connection-problems-in-windows) y
[Wi‑Fi](https://support.microsoft.com/en-us/windows/fix-wi-fi-connection-issues-in-windows-9424a1f7-6a3b-65a6-4d78-7f07eee84d2c).

## Por qué no se aplican “optimizaciones” universales

### Forzar DNS público

No aumenta por definición el ancho de banda y puede romper Active Directory,
split DNS, VPN, filtrado, portales cautivos y políticas. El DNS correcto es el
que corresponde al diseño de la red y a la medición; cambiarlo requiere
autorización y un plan de reversión.

### Fijar MTU por intuición

La MTU depende del trayecto, encapsulación y túneles. Un valor arbitrario puede
generar fragmentación o black holes de Path MTU Discovery. Sólo debe cambiarse
con evidencia repetible y conocimiento del enlace extremo a extremo.

### Deshabilitar TCP autotuning

Es una configuración global del host. Desactivarla puede reducir throughput en
enlaces de alta latencia y ocultar la causa real. Una incompatibilidad concreta
se reproduce y se corrige de forma controlada; no se usa como “tweak”.

### Deshabilitar offloads del adaptador

RSS, checksum/segmentation offload y otras capacidades dependen de hardware,
driver, virtualización y carga. Desactivarlas sin medir puede aumentar CPU y
reducir rendimiento. Primero se actualiza/valida el driver y se aísla una
incompatibilidad específica.

### Restablecer el firewall

Elimina excepciones locales y puede cortar aplicaciones, administración remota
o controles definidos. En equipos gestionados, GPO/MDM puede reaplicar una parte
y dejar otra inconsistente. Hay que inspeccionar perfil, regla y política
efectiva; el reset global no pertenece al flujo automático.

### No convertir telemetría breve en una promesa

Las muestras ICMP y de tiempo de conexión sirven para detectar señales, no para
certificar rendimiento sostenido. El motor sólo eleva advertencias de pérdida o
latencia con la muestra predeterminada de seis o más observaciones y pide una
prueba prolongada antes de optimizar. Los deltas de contadores del adaptador se
preservan alrededor del tráfico de prueba, pero sin denominador de paquetes no
gobiernan por sí solos `Healthy`/`Degraded`.

## Optimización basada en evidencia

“Más rápido” no es un criterio de aceptación. Antes de optimizar, definí qué
métrica está fuera de objetivo:

- **throughput** sostenido de subida o bajada;
- **latencia** y variación (jitter);
- **pérdida** de paquetes;
- tiempo de **resolución DNS**;
- tiempo de conexión y respuesta de una aplicación concreta.

Procedimiento recomendado:

1. Establecé el valor esperado según enlace, plan contratado, Wi‑Fi, VPN y
   servicio; no uses la velocidad nominal como promesa de extremo a extremo.
2. Controlá las condiciones: mismo equipo, alimentación, horario, destino,
   interfaz y carga. Pausá sincronizaciones o transferencias sólo si está
   autorizado y registralo.
3. Compará Ethernet con Wi‑Fi cuando sea posible. En Wi‑Fi registrá banda,
   intensidad/calidad, tasa de enlace, canal, interferencia, distancia y roaming.
4. Separá rendimiento de **LAN** y de **Internet** mediante un endpoint de prueba
   autorizado. Si LAN ya es lenta, cambiar DNS o culpar al ISP no sirve.
5. Correlacioná CPU, memoria, disco, driver, energía, VPN/EDR y procesos en
   segundo plano; el cuello de botella puede no estar en la red.
6. Cambiá una sola variable: cable/puerto, ubicación/canal, driver validado,
   configuración del adaptador o política de QoS según el responsable de esa
   capa.
7. Repetí varias muestras y compará distribución, no sólo el mejor resultado.
   Documentá si mejoró la métrica objetivo y si aparecieron regresiones.

La estrategia profesional aporta **un proceso controlado y auditable**, pero no
puede garantizar un resultado físico que el equipo no controla. Si el límite
está en cobertura, hardware, ISP o servicio externo, la optimización correcta es
escalar con evidencia o rediseñar esa capa.

## Cómo interpretar el resultado

- **Todos los tests pasan, el síntoma sigue:** investigar aplicación, servicio,
  proxy/VPN, rendimiento intermitente o expectativas de ancho de banda.
- **Hay IP válida pero no gateway:** problema local de enlace/segmento, ruta,
  VLAN o gateway; DNS todavía no es el foco.
- **Gateway responde, IP externa no:** revisar ruta, firewall aguas arriba,
  proveedor o caída externa.
- **IP externa funciona, nombre no:** aislar DNS configurado, zona, política o
  caché.
- **Sólo una interfaz falla:** comparar driver, configuración y medio con otra
  interfaz; no resetear todas.
- **Varios equipos fallan:** preservar timestamps y escalar al dominio común.

Una mejora real se demuestra repitiendo la **misma prueba**, bajo condiciones
comparables, antes y después. Un speed test aislado no distingue congestión,
Wi‑Fi, servidor, ISP ni carga local.

## Evidencia para escalamiento

Entregá, con autorización y datos sensibles redactados:

- alcance y equipos afectados;
- timestamps con zona horaria;
- adaptador/medio y direccionamiento relevante;
- prueba exacta que falla y mensaje/código;
- gateway, destino/puerto, DNS consultado y resultado;
- ruta/trazado cuando aporte información;
- cambios realizados y reversión aplicada;
- resultado de la misma prueba después de cada cambio.

Eso permite que redes, seguridad, ISP o el proveedor del servicio continúen el
análisis sin repetir acciones destructivas.

## Códigos y logs del script

| Código | Interpretación |
|---:|---|
| `0` | Estado sano o reparación verificada sin degradación detectada. |
| `10` | Conectividad operativa con degradación, resultados parciales o pruebas globales no atribuibles al scope. |
| `20` | Diagnóstico negativo o falla no resuelta. |
| `21` | Se preservó el diagnóstico inicial, pero la remediación solicitada requiere administrador. |
| `22` | El operador declinó explícitamente una acción disruptiva; no se usa para “sin adaptador elegible” ni entrada inválida. |
| `23` | DHCP, Winsock o TCP/IP informó éxito con reinicio; estado `VerificationPendingRestart`, dominante ante errores posteriores de resumen. |
| `30` | Error interno o precondición técnica incumplida. |

Con `23`, la medición realizada antes de reiniciar se conserva como evidencia,
pero no es una postcondición final y no habilita más escalaciones. Reiniciá
Windows cuando sea seguro y repetí `-DiagnoseOnly`; recién esa nueva sesión
puede confirmar el estado operativo.

Cada ejecución crea una carpeta distinta bajo `logs\` con el patrón
`network-AAAAMMDD-HHmmss-PID[_N]`; el sufijo opcional evita colisiones. Incluye
`snapshot-initial.json`, inventarios CSV, diagnósticos JSON, `session.log` y
resúmenes TXT/JSON. Guardá la carpeta junto con el timestamp, modo utilizado y
prueba del síntoma. Un código `0` valida el flujo ejecutado, no garantiza que
hardware, ISP o el servicio externo estén sanos. Aunque proxy, PAC y URLs se
redactan antes de persistir credenciales y partes sensibles, los artefactos no
son anónimos: revisalos antes de compartirlos.
