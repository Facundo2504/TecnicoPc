from pathlib import Path
from reportlab.lib import colors
from reportlab.lib.enums import TA_CENTER, TA_LEFT
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
from reportlab.lib.units import mm
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (
    SimpleDocTemplate, Paragraph, Spacer, Table, TableStyle,
    PageBreak, KeepTogether
)

ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / "output" / "pdf" / "Manual-Practico-TecnicoPc.pdf"
OUTPUT.parent.mkdir(parents=True, exist_ok=True)

# Paleta sobria para soporte IT.
NAVY = colors.HexColor("#14263D")
BLUE = colors.HexColor("#1677A6")
CYAN = colors.HexColor("#26A7C9")
GREEN = colors.HexColor("#2E8B72")
AMBER = colors.HexColor("#D99024")
RED = colors.HexColor("#B54444")
INK = colors.HexColor("#243342")
MUTED = colors.HexColor("#607080")
LIGHT = colors.HexColor("#F3F6F8")
LINE = colors.HexColor("#D7E0E6")
WHITE = colors.white

font_dir = Path(r"C:\Windows\Fonts")
font_candidates = {
    "UI": font_dir / "segoeui.ttf",
    "UI-Bold": font_dir / "segoeuib.ttf",
    "Mono": font_dir / "consola.ttf",
    "Mono-Bold": font_dir / "consolab.ttf",
}
for name, path in font_candidates.items():
    if path.exists():
        pdfmetrics.registerFont(TTFont(name, str(path)))

UI = "UI" if "UI" in pdfmetrics.getRegisteredFontNames() else "Helvetica"
UI_BOLD = "UI-Bold" if "UI-Bold" in pdfmetrics.getRegisteredFontNames() else "Helvetica-Bold"
MONO = "Mono" if "Mono" in pdfmetrics.getRegisteredFontNames() else "Courier"
MONO_BOLD = "Mono-Bold" if "Mono-Bold" in pdfmetrics.getRegisteredFontNames() else "Courier-Bold"

styles = getSampleStyleSheet()
styles.add(ParagraphStyle(
    name="CoverTitle", fontName=UI_BOLD, fontSize=30, leading=34,
    textColor=NAVY, alignment=TA_LEFT, spaceAfter=8
))
styles.add(ParagraphStyle(
    name="CoverSub", fontName=UI, fontSize=14, leading=20,
    textColor=MUTED, spaceAfter=14
))
styles.add(ParagraphStyle(
    name="H1x", fontName=UI_BOLD, fontSize=20, leading=24,
    textColor=NAVY, spaceBefore=0, spaceAfter=10
))
styles.add(ParagraphStyle(
    name="H2x", fontName=UI_BOLD, fontSize=13, leading=17,
    textColor=BLUE, spaceBefore=7, spaceAfter=5
))
styles.add(ParagraphStyle(
    name="Bodyx", fontName=UI, fontSize=9.7, leading=14,
    textColor=INK, spaceAfter=5
))
styles.add(ParagraphStyle(
    name="Smallx", fontName=UI, fontSize=8.2, leading=11,
    textColor=MUTED
))
styles.add(ParagraphStyle(
    name="TableHead", fontName=UI_BOLD, fontSize=8.4, leading=10,
    textColor=WHITE, alignment=TA_LEFT
))
styles.add(ParagraphStyle(
    name="TableCell", fontName=UI, fontSize=8.2, leading=10.5,
    textColor=INK
))
styles.add(ParagraphStyle(
    name="TableCellBold", fontName=UI_BOLD, fontSize=8.2, leading=10.5,
    textColor=NAVY
))
styles.add(ParagraphStyle(
    name="CodeX", fontName=MONO, fontSize=8.4, leading=11,
    textColor=colors.HexColor("#163143")
))
styles.add(ParagraphStyle(
    name="Callout", fontName=UI, fontSize=9.2, leading=13,
    textColor=INK
))
styles.add(ParagraphStyle(
    name="CalloutTitle", fontName=UI_BOLD, fontSize=10, leading=13,
    textColor=NAVY
))
styles.add(ParagraphStyle(
    name="CenterSmall", fontName=UI, fontSize=8.3, leading=11,
    textColor=MUTED, alignment=TA_CENTER
))


def P(text, style="Bodyx"):
    return Paragraph(text, styles[style])


def section_title(number, title):
    bar = Table([
        [P(str(number), "TableHead"), P(title, "H1x")]
    ], colWidths=[12*mm, 163*mm])
    bar.setStyle(TableStyle([
        ("BACKGROUND", (0,0), (0,0), BLUE),
        ("ALIGN", (0,0), (0,0), "CENTER"),
        ("VALIGN", (0,0), (-1,-1), "MIDDLE"),
        ("LEFTPADDING", (0,0), (0,0), 0),
        ("RIGHTPADDING", (0,0), (0,0), 0),
        ("TOPPADDING", (0,0), (0,0), 5),
        ("BOTTOMPADDING", (0,0), (0,0), 5),
        ("LEFTPADDING", (1,0), (1,0), 8),
        ("TOPPADDING", (1,0), (1,0), 0),
        ("BOTTOMPADDING", (1,0), (1,0), 0),
    ]))
    return bar


def callout(title, body, accent=BLUE, bg=LIGHT):
    t = Table([
        ["", P(title, "CalloutTitle")],
        ["", P(body, "Callout")],
    ], colWidths=[3*mm, 172*mm])
    t.setStyle(TableStyle([
        ("BACKGROUND", (0,0), (-1,-1), bg),
        ("BACKGROUND", (0,0), (0,-1), accent),
        ("SPAN", (0,0), (0,1)),
        ("VALIGN", (0,0), (-1,-1), "TOP"),
        ("LEFTPADDING", (1,0), (1,-1), 8),
        ("RIGHTPADDING", (1,0), (1,-1), 8),
        ("TOPPADDING", (1,0), (1,0), 7),
        ("BOTTOMPADDING", (1,0), (1,0), 2),
        ("TOPPADDING", (1,1), (1,1), 1),
        ("BOTTOMPADDING", (1,1), (1,1), 8),
    ]))
    return t


def code_block(lines):
    body = "<br/>".join(line.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;") for line in lines)
    t = Table([[P(body, "CodeX")]], colWidths=[175*mm])
    t.setStyle(TableStyle([
        ("BACKGROUND", (0,0), (-1,-1), colors.HexColor("#EAF1F5")),
        ("BOX", (0,0), (-1,-1), 0.7, LINE),
        ("LEFTPADDING", (0,0), (-1,-1), 9),
        ("RIGHTPADDING", (0,0), (-1,-1), 9),
        ("TOPPADDING", (0,0), (-1,-1), 7),
        ("BOTTOMPADDING", (0,0), (-1,-1), 7),
    ]))
    return t


def checklist(items):
    rows = [[P("□", "TableCellBold"), P(item, "Bodyx")] for item in items]
    t = Table(rows, colWidths=[7*mm, 168*mm])
    t.setStyle(TableStyle([
        ("VALIGN", (0,0), (-1,-1), "TOP"),
        ("LEFTPADDING", (0,0), (-1,-1), 0),
        ("RIGHTPADDING", (0,0), (-1,-1), 3),
        ("TOPPADDING", (0,0), (-1,-1), 1),
        ("BOTTOMPADDING", (0,0), (-1,-1), 2),
        ("TEXTCOLOR", (0,0), (0,-1), BLUE),
    ]))
    return t


def numbered_steps(items, color=BLUE):
    rows = []
    for idx, item in enumerate(items, 1):
        rows.append([P(str(idx), "TableHead"), P(item, "Bodyx")])
    t = Table(rows, colWidths=[9*mm, 166*mm])
    style = [
        ("VALIGN", (0,0), (-1,-1), "TOP"),
        ("BACKGROUND", (0,0), (0,-1), color),
        ("ALIGN", (0,0), (0,-1), "CENTER"),
        ("LEFTPADDING", (0,0), (0,-1), 0),
        ("RIGHTPADDING", (0,0), (0,-1), 0),
        ("TOPPADDING", (0,0), (0,-1), 4),
        ("BOTTOMPADDING", (0,0), (0,-1), 4),
        ("LEFTPADDING", (1,0), (1,-1), 8),
        ("RIGHTPADDING", (1,0), (1,-1), 0),
        ("TOPPADDING", (1,0), (1,-1), 2),
        ("BOTTOMPADDING", (1,0), (1,-1), 5),
    ]
    t.setStyle(TableStyle(style))
    return t


def data_table(headers, rows, widths, font_size=8.2):
    data = [[P(h, "TableHead") for h in headers]]
    for row in rows:
        data.append([P(str(cell), "TableCell") for cell in row])
    t = Table(data, colWidths=widths, repeatRows=1)
    ts = [
        ("BACKGROUND", (0,0), (-1,0), NAVY),
        ("VALIGN", (0,0), (-1,-1), "TOP"),
        ("GRID", (0,0), (-1,-1), 0.35, LINE),
        ("LEFTPADDING", (0,0), (-1,-1), 5),
        ("RIGHTPADDING", (0,0), (-1,-1), 5),
        ("TOPPADDING", (0,0), (-1,-1), 4),
        ("BOTTOMPADDING", (0,0), (-1,-1), 4),
    ]
    for r in range(1, len(data)):
        if r % 2 == 0:
            ts.append(("BACKGROUND", (0,r), (-1,r), LIGHT))
    t.setStyle(TableStyle(ts))
    return t


def workflow_card(title, steps, accent):
    rows = [[P(title, "CalloutTitle")]]
    rows += [[P(step, "Bodyx")] for step in steps]
    t = Table(rows, colWidths=[82*mm])
    style = [
        ("BACKGROUND", (0,0), (0,0), accent),
        ("TEXTCOLOR", (0,0), (0,0), WHITE),
        ("BOX", (0,0), (-1,-1), 0.6, LINE),
        ("LEFTPADDING", (0,0), (-1,-1), 8),
        ("RIGHTPADDING", (0,0), (-1,-1), 8),
        ("TOPPADDING", (0,0), (-1,-1), 5),
        ("BOTTOMPADDING", (0,0), (-1,-1), 5),
    ]
    t.setStyle(TableStyle(style))
    return t


def draw_page(canvas, doc):
    canvas.saveState()
    width, height = A4
    if doc.page > 1:
        canvas.setStrokeColor(LINE)
        canvas.setLineWidth(0.6)
        canvas.line(18*mm, height-14*mm, width-18*mm, height-14*mm)
        canvas.setFont(UI_BOLD, 8)
        canvas.setFillColor(NAVY)
        canvas.drawString(18*mm, height-11*mm, "TECNICOPC - MANUAL PRACTICO")
    canvas.setStrokeColor(LINE)
    canvas.line(18*mm, 13*mm, width-18*mm, 13*mm)
    canvas.setFont(UI, 7.5)
    canvas.setFillColor(MUTED)
    canvas.drawString(18*mm, 8.5*mm, "Guia de uso simple - Windows 10/11")
    canvas.drawRightString(width-18*mm, 8.5*mm, f"Pagina {doc.page}")
    canvas.restoreState()


doc = SimpleDocTemplate(
    str(OUTPUT), pagesize=A4,
    rightMargin=18*mm, leftMargin=18*mm,
    topMargin=20*mm, bottomMargin=18*mm,
    title="Manual practico de TecnicoPc",
    author="TecnicoPc",
    subject="Guia simple para usar los scripts de soporte"
)

story = []

# Portada
story += [Spacer(1, 30*mm)]
label = Table([[P("GUIA RAPIDA DE SOPORTE", "TableHead")]], colWidths=[56*mm])
label.setStyle(TableStyle([
    ("BACKGROUND", (0,0), (-1,-1), BLUE),
    ("LEFTPADDING", (0,0), (-1,-1), 8),
    ("RIGHTPADDING", (0,0), (-1,-1), 8),
    ("TOPPADDING", (0,0), (-1,-1), 5),
    ("BOTTOMPADDING", (0,0), (-1,-1), 5),
]))
story += [label, Spacer(1, 8*mm)]
story += [P("Manual práctico<br/>TecnicoPc", "CoverTitle")]
story += [P("Cómo elegir, ejecutar e interpretar los scripts sin aplicar cambios a ciegas.", "CoverSub")]
story += [Spacer(1, 7*mm)]
story += [callout(
    "Idea central",
    "Primero reuní evidencia. Después elegí la acción mínima que corresponda al síntoma. "
    "Un script exitoso confirma que el procedimiento terminó; no garantiza que una causa externa haya desaparecido.",
    accent=GREEN, bg=colors.HexColor("#EAF5F1")
)]
story += [Spacer(1, 11*mm)]
story += [P("Este manual te ayuda a:", "H2x")]
story += [checklist([
    "Preparar el equipo antes de intervenir.",
    "Elegir el script correcto según el problema.",
    "Usar Network Repair sin empezar por un reset.",
    "Leer códigos de salida y localizar los logs.",
])]
story += [Spacer(1, 14*mm)]
story += [P("Versión 1.0 - Agosto 2026", "Smallx")]
story += [P("Uso recomendado: técnicos de soporte y operadores con conocimientos básicos de Windows.", "Smallx")]
story.append(PageBreak())

# Preparación
story += [section_title(1, "Antes de ejecutar") , Spacer(1, 5*mm)]
story += [callout(
    "No arranques con 99-full-safe-repair.bat",
    "Ese flujo es amplio. Usalo únicamente cuando el diagnóstico general lo justifique. Para un síntoma concreto, empezá por su script específico.",
    accent=AMBER, bg=colors.HexColor("#FFF5E5")
), Spacer(1, 5*mm)]
story += [P("Preparación mínima", "H2x")]
story += [checklist([
    "Guardá el trabajo del usuario y cerrá aplicaciones importantes.",
    "Confirmá si el equipo tiene BitLocker y acceso a la clave de recuperación.",
    "Anotá si usa VPN, proxy, IP fija, DNS corporativo o acceso remoto.",
    "Asegurá alimentación estable antes de operaciones largas.",
    "Empezá por diagnóstico y conservá los resultados en logs.",
])]
story += [Spacer(1, 4*mm), P("Cómo abrir y ejecutar", "H2x")]
story += [numbered_steps([
    "Abrí la carpeta del proyecto <b>TecnicoPc</b>.",
    "Para uso simple, abrí el BAT numerado correspondiente. Windows solicitará UAC cuando la acción lo requiera.",
    "Para pasar opciones, abrí CMD o PowerShell en la carpeta del proyecto y ejecutá el BAT con argumentos.",
    "Al finalizar, revisá el código mostrado y la carpeta <b>logs</b>.",
])]
story += [Spacer(1, 5*mm)]
story += [code_block([
    r"cd /d C:\ruta\a\TecnicoPc",
    r"Scripts\01-system-info.bat",
])]
story += [Spacer(1, 5*mm)]
story += [callout(
    "Cuándo detenerte",
    "Si el disco hace ruidos, se desconecta, informa errores SMART, desaparecen archivos o el acceso remoto es tu única entrada, no sigas con acciones intensivas o disruptivas. Respaldá y escalá.",
    accent=RED, bg=colors.HexColor("#FCEEEE")
)]
story.append(PageBreak())

# Mapa de scripts
story += [section_title(2, "Qué script usar"), Spacer(1, 4*mm)]
script_rows = [
    ("01", "System Info", "Inventario de Windows, hardware y red.", "Diagnóstico"),
    ("02", "Health Report", "Espacio, servicios, reinicio pendiente y eventos.", "Diagnóstico"),
    ("03", "Disk Check", "Comprueba el volumen sin reparar.", "Diagnóstico"),
    ("04", "SFC Verify", "Verifica archivos protegidos.", "Diagnóstico"),
    ("05", "DISM Scan", "Comprueba la imagen y el almacén de Windows.", "Diagnóstico"),
    ("06", "SFC Repair", "Repara sólo con evidencia Repairable.", "Reparación"),
    ("07", "DISM Restore", "Repara sólo con ScanHealth Repairable.", "Reparación"),
    ("08", "Network Repair", "Diagnóstico por capas y reparación escalonada.", "Mixto"),
    ("09", "Windows Update", "Repara servicios y cachés de Update.", "Disruptivo"),
    ("10", "Defender Scan", "Inicia un análisis completo de Defender.", "Diagnóstico"),
    ("11", "Temp Clean", "Borra .tmp/.temp directos antiguos del usuario.", "Conservador"),
    ("12", "Startup", "Inventario de procesos y elementos de inicio.", "Diagnóstico"),
    ("13", "Event Logs", "Exporta eventos de Sistema y Aplicación.", "Evidencia"),
    ("14", "Disk Scheduled", "Programa y verifica Autochk al reiniciar.", "Avanzado"),
    ("15", "RAM Test", "Abre Diagnóstico de memoria de Windows.", "Diagnóstico"),
    ("99", "Full Safe", "Flujo amplio, dirigido por evidencia.", "Mixto"),
]
story += [data_table(
    ["Nº", "Script", "Uso principal", "Tipo"],
    script_rows,
    [10*mm, 34*mm, 96*mm, 35*mm]
)]
story += [Spacer(1, 5*mm)]
story += [callout(
    "Importante",
    "No ejecutes _run-toolkit.bat ni 00-admin-check.bat directamente: son helpers internos. Los BAT de la raíz son compatibilidad heredada; para procedimientos nuevos usá siempre Scripts\\01...15 y Scripts\\99.",
    accent=BLUE
)]
story.append(PageBreak())

# Flujos por síntoma
story += [section_title(3, "Flujos recomendados por síntoma"), Spacer(1, 5*mm)]
left = workflow_card("Sin Internet, cortes o lentitud de red", [
    "1. Ejecutá 08 con -DiagnoseOnly.",
    "2. Revisá la capa que falla.",
    "3. Usá -Repair sólo si la propuesta coincide.",
    "4. Repetí -DiagnoseOnly para verificar.",
], BLUE)
right = workflow_card("PC lento o inestable", [
    "1. 01 - System Info",
    "2. 02 - Health Report",
    "3. 03 - Disk Check",
    "4. 12 - Startup Diagnostics",
    "5. 10 - Defender, si corresponde",
], GREEN)
t = Table([[left, right]], colWidths=[87.5*mm, 87.5*mm])
t.setStyle(TableStyle([("VALIGN", (0,0), (-1,-1), "TOP"), ("LEFTPADDING", (0,0), (-1,-1), 0), ("RIGHTPADDING", (0,0), (-1,-1), 5)]))
story += [t, Spacer(1, 6*mm)]
left = workflow_card("Errores de Windows o archivos dañados", [
    "1. 04 - SFC Verify",
    "2. 05 - DISM Scan",
    "3. Si DISM = Repairable, usar 07.",
    "4. Con DISM limpio, usar 06 si SFC = Repairable.",
    "5. Si aparece 3010, reiniciar y verificar.",
], AMBER)
right = workflow_card("Problemas de Windows Update", [
    "1. Ejecutá 02 para contexto.",
    "2. Confirmá red, proxy y políticas.",
    "3. Usá 09 con ventana de mantenimiento.",
    "4. Revisá backups y servicios en logs.",
], RED)
t = Table([[left, right]], colWidths=[87.5*mm, 87.5*mm])
t.setStyle(TableStyle([("VALIGN", (0,0), (-1,-1), "TOP"), ("LEFTPADDING", (0,0), (-1,-1), 0), ("RIGHTPADDING", (0,0), (-1,-1), 5)]))
story += [t, Spacer(1, 6*mm)]
story += [P("Otros casos rápidos", "H2x")]
story += [data_table(
    ["Síntoma", "Primero", "Después, sólo si corresponde"],
    [
        ("Poco espacio temporal", "02 - Health Report", "11 - Temp Clean, desde consola no elevada"),
        ("Errores de disco", "03 - Disk Check", "Backup y 14 sólo con ventana de reinicio"),
        ("Sospecha de RAM", "02 - Health Report", "15 - RAM Test y coordinar reinicio"),
        ("Necesitás evidencia", "01 y 02", "13 - Exportar eventos"),
    ],
    [52*mm, 50*mm, 73*mm]
)]
story += [Spacer(1, 5*mm)]
story += [callout(
    "Regla profesional",
    "Si una acción no cambia la prueba objetiva, no la repitas en bucle. Conservá la evidencia y escalá a la siguiente capa.",
    accent=GREEN, bg=colors.HexColor("#EAF5F1")
)]
story.append(PageBreak())

# Network Repair
story += [section_title(4, "Network Repair paso a paso"), Spacer(1, 5*mm)]
story += [P("Empezá siempre por diagnóstico explícito", "H2x")]
story += [code_block([
    r"Scripts\08-network-repair.bat -DiagnoseOnly",
    r"Scripts\08-network-repair.bat -DiagnoseOnly -InterfaceAlias ""Wi-Fi""",
])]
story += [Spacer(1, 4*mm)]
mode_rows = [
    ("DiagnoseOnly", "Observa y genera evidencia. No modifica la configuración.", "Recomendado primero"),
    ("Repair", "Diagnostica, aplica medidas pertinentes y confirma las disruptivas.", "Uso interactivo"),
    ("NonInteractive", "Sólo medidas conservadoras habilitadas por la causa.", "Sin resets ni flush DNS"),
]
story += [data_table(["Modo", "Qué hace", "Uso"], mode_rows, [35*mm, 95*mm, 45*mm])]
story += [Spacer(1, 5*mm), P("Orden de diagnóstico", "H2x")]
story += [numbered_steps([
    "Adaptador y enlace: cable, Wi-Fi, estado operativo y errores.",
    "Direccionamiento: DHCP, IPv4, IPv6 y direcciones APIPA.",
    "Pila local y gateway: conectividad dentro del equipo y la LAN.",
    "Salida externa: ruta y conectividad IP.",
    "DNS: resolución de nombres.",
    "HTTPS, proxy, VPN, TLS o servicio externo.",
], color=CYAN)]
story += [Spacer(1, 5*mm)]
story += [callout(
    "No existe un reset universal",
    "El script no cambia servidores DNS, MTU, offloads, firewall ni rutas por intuición. Los resets de adaptador, Winsock o TCP/IP se bloquean en sesiones remotas y cuando hay configuración estática que no puede protegerse.",
    accent=RED, bg=colors.HexColor("#FCEEEE")
)]
story += [Spacer(1, 5*mm), P("Códigos de Network Repair", "H2x")]
network_codes = [
    ("0", "Sano o reparación verificada"), ("10", "Operativo con degradación"),
    ("20", "Falla no resuelta"), ("21", "Requiere administrador"),
    ("22", "Acción disruptiva declinada"), ("23", "Reinicio y verificación pendiente"),
    ("30", "Error interno o precondición incumplida"),
]
story += [data_table(["Código", "Interpretación"], network_codes, [25*mm, 150*mm])]
story.append(PageBreak())

# Resultados y cierre
story += [section_title(5, "Cómo leer el resultado"), Spacer(1, 5*mm)]
story += [P("Códigos de los scripts core", "H2x")]
core_codes = [
    ("0", "Procedimiento completado con evidencia positiva."),
    ("1", "Falló una operación requerida."),
    ("2", "Acción, parámetro o requisito inválido/no disponible."),
    ("3", "El operador canceló, incluso al rechazar UAC."),
    ("4", "Resultado parcial, Repairable o no concluyente."),
    ("5", "La acción requiere elevación."),
    ("3010", "Reinicio requerido para completar o verificar."),
]
story += [data_table(["Código", "Qué significa"], core_codes, [25*mm, 150*mm])]
story += [Spacer(1, 5*mm), P("Dónde están los logs", "H2x")]
story += [code_block([
    r"Core:    logs\sessions\<sesion>\summary.txt",
    r"         logs\sessions\<sesion>\manifest.json",
    r"Red:     logs\network-AAAAMMDD-HHmmss-PID\summary.txt",
    r"         logs\network-AAAAMMDD-HHmmss-PID\summary.json",
])]
story += [Spacer(1, 4*mm)]
story += [P("Leé primero summary.txt. Después revisá manifest.json y la salida de cada paso si necesitás más detalle. Los logs pueden contener hostname, usuario, IP, dominio, eventos y rutas: no los publiques sin autorización.", "Bodyx")]
story += [Spacer(1, 4*mm), P("Checklist de cierre", "H2x")]
story += [checklist([
    "Registré el síntoma original y el alcance.",
    "Guardé la evidencia anterior a cualquier cambio.",
    "Anoté el script, modo y código de salida.",
    "Repetí la prueba objetiva después de intervenir.",
    "Si apareció 3010 o 23, reinicié y abrí una sesión nueva de diagnóstico.",
    "Si el problema continúa, escalé con logs y sin repetir resets a ciegas.",
])]
story += [Spacer(1, 5*mm)]
story += [callout(
    "Recordatorio final",
    "Un código 0 significa que el procedimiento cumplió su postcondición. No demuestra por sí solo que hardware, ISP, firmware, políticas corporativas o servicios externos estén sanos.",
    accent=BLUE
)]
story += [Spacer(1, 8*mm)]
story += [P("Documentación completa en README.md y docs\\ dentro del proyecto.", "CenterSmall")]

doc.build(story, onFirstPage=draw_page, onLaterPages=draw_page)
print(str(OUTPUT))
