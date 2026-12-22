<p align="center">
  <img src="docs/images/mascot.gif" width="200" alt="Mascota slime pixelada animada de MacHelper respirando, saludando, saltando y celebrando">
</p>

<h1 align="center">MacHelper</h1>

<p align="center">
  <b>Monitor en la barra de menús en Swift nativo, control de ventiladores, limpiador, analizador de disco y CLI lista para IA para macOS 14+ (Apple Silicon; Intel experimental).</b>
</p>

<p align="center">
  <a href="https://github.com/smile-minecraft/MacHelper/releases/latest"><img src="https://img.shields.io/github/v/release/smile-minecraft/MacHelper?label=Release&color=5b8def" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1f2430" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Platform-Apple%20Silicon%20%7C%20Intel%20(experimental)-1f2430" alt="Apple Silicon principal; Intel experimental (sin probar en hardware real)">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-4cc38a" alt="MIT license"></a>
  <a href="https://smile-minecraft.github.io/MacHelper/"><img src="https://img.shields.io/badge/Website-Docs-5b8def" alt="Sitio web y documentación"></a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.zh-Hant.md">繁體中文</a> ·
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.ko.md">한국어</a> ·
  <b>Español</b>
</p>

<p align="center">
  <a href="#por-qué-machelper">Por qué MacHelper</a> ·
  <a href="#instalación">Instalación</a> ·
  <a href="#desinstalación">Desinstalación</a> ·
  <a href="#funciones">Funciones</a> ·
  <a href="#privacidad">Privacidad</a> ·
  <a href="#primer-inicio">Primer inicio</a> ·
  <a href="#línea-de-comandos">CLI</a> ·
  <a href="#úsalo-con-agentes-de-ia">Agentes de IA</a> ·
  <a href="#compatibilidad">Compatibilidad</a> ·
  <a href="#preguntas-frecuentes">FAQ</a> ·
  <a href="#compilar-desde-el-código-fuente">Compilar</a>
</p>

---

MacHelper es una app de barra de menús y CLI gratuita, con licencia MIT y escrita en Swift nativo para macOS 14 o posterior. Apple Silicon es la plataforma principal y probada; las versiones se publican como binarios universales que se pueden instalar en Macs Intel, aunque el soporte Intel es experimental porque no se ha probado en hardware Intel real. Reúne monitor del sistema, control de ventiladores, limpiador de cachés y basura, analizador de espacio en disco, desinstalador de apps, gestión de ítems de inicio, actualizaciones de Homebrew, avisos, ajustes del sistema, diagnósticos de cables USB-C y una mascota slime reactiva.

La CLI `machelper` incluida habla `--json`, genera un informe de diagnóstico anonimizado en una sola llamada (`machelper report --json`) e instala skills integradas para asistentes de programación con IA como Claude Code y Codex. Cualquier comando que modifica archivos muestra una vista previa primero y no cambia nada hasta que pasas `--yes`.

## Por qué MacHelper

MacHelper sustituye un conjunto de utilidades de pago independientes por una sola app local por defecto:

| Capacidad | Sustituye a | Enfoque de MacHelper |
|---|---|---|
| **Monitor del sistema y barra de menús** | iStat Menus | Sensores nativos SwiftUI/AppKit, desglose P/E cores, historial 1h/24h/7d, 8 estilos en la barra de menús |
| **Control y curvas de ventiladores** | Macs Fan Control | RPM fijas o curvas de temperatura personalizadas, modo «solo subir», perfiles por app y alimentación |
| **Limpieza y mantenimiento** | CleanMyMac | Reglas declarativas, vista previa por defecto, Papelera en riesgo medio/alto, rutas protegidas |
| **Análisis de espacio en disco** | DaisyDisk | Gráfico solar y mapa de árbol rápidos con `getattrlistbulk`, duplicados con clones APFS, control de crecimiento |
| **Desinstalador de apps** | AppCleaner | Detección por ID de paquete, helpers, contenedores, `launchd` y zap de Homebrew + restos huérfanos |
| **Automatización con agentes de IA** | *Exclusivo de MacHelper* | Diagnóstico anonimizado `machelper report --json`, puerta `--yes` y skills para agentes |

## Instalación

```sh
brew install --cask smile-minecraft/tap/machelper
```

También puedes descargar `MacHelper-<versión>.dmg` desde [Releases](https://github.com/smile-minecraft/MacHelper/releases/latest) y arrastrar **MacHelper** a Aplicaciones. Cada publicación está firmada con Developer ID, notarizada por Apple y publicada con sumas de verificación en `SHA256SUMS.txt`. También hay notas de resumen y novedades de versión en el [sitio web de MacHelper](https://smile-minecraft.github.io/MacHelper/).

**Actualizaciones automáticas:** MacHelper busca actualizaciones en segundo plano y muestra el botón **Actualizar a x.y.z** en la barra lateral, el panel de la barra de menús y Ajustes. No descarga ni instala nada hasta que lo pulsas. Las notas de la versión se muestran en el idioma elegido para la app.

### Desinstalación

- **Homebrew:** ejecuta `brew uninstall --cask machelper`. Añade `--zap` (`brew uninstall --cask --zap machelper`) para eliminar también ajustes, cachés, registros e historial.
- **Instalación manual:** arrastra **MacHelper** a la Papelera.

Si el Helper root está activado, puedes desactivarlo antes en **Ajustes → Helper → Desactivar Helper**. Tras eliminar la app, el Helper devuelve los ventiladores al control automático del sistema, borra su propia configuración y termina en pocos minutos.

## Funciones

### Recorrido por la interfaz

En la barra de menús, cada métrica puede mostrarse como texto, línea, columnas, barra, anillo, bloques, píldora de calor o doble línea. Al hacer clic en un elemento se abre la ventana emergente; al abrir la ventana principal, se inicia en Resumen.

<p align="center">
  <img src="docs/images/menubar.png" width="320" alt="Elementos de MacHelper en la barra de menús mostrando CPU al 18 por ciento con línea de tendencia, memoria al 54 por ciento y temperatura a 46 grados">
</p>

<p align="center">
  <img src="docs/images/overview.png" width="860" alt="Ventana Resumen de MacHelper mostrando la mascota slime pixelada, una puntuación de salud de 96, ocho tarjetas de métricas en directo y las apps con mayor consumo">
</p>

La ventana emergente de la barra de menús divide las lecturas en pestañas para CPU, GPU, memoria, SSD, red y energía (además de batería y accesorios conectados en los Macs que dispongan de ellos), con controles de ventiladores y accesos directos a las herramientas de la app en la parte inferior:

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-cpu.png" width="300" alt="Pestaña CPU de la ventana emergente de la barra de menús mostrando anillos de temperatura, uso y carga, gráfica de historial de uso, barras por núcleo, detalles, procesos principales y accesos directos a herramientas">
      <br>
      <sub><b>Pestaña CPU:</b> indicadores en anillo, actividad por núcleo P/E, procesos principales y enlaces rápidos a herramientas.</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-power.png" width="300" alt="Pestaña Energía de la ventana emergente de la barra de menús mostrando un total del sistema de 11.2 W repartido entre CPU, GPU, memoria y resto del sistema, historial de consumo, RPM de ventiladores, temperaturas de componentes y preajustes de modo del ventilador">
      <br>
      <sub><b>Pestaña Energía:</b> desglose de consumo del sistema, RPM de ventiladores, temperaturas de sensores y preajustes de modo del ventilador.</sub>
    </td>
  </tr>
</table>

En la ventana completa, **Monitor**, **Revisión de estado** y **Análisis del disco** profundizan en las lecturas históricas, las comprobaciones del sistema y el uso del almacenamiento:

<table>
  <tr>
    <td width="50%" valign="top">
      <h4>Monitor del sistema</h4>
      <img src="docs/images/monitor.png" alt="Vista Monitor mostrando gráficas en directo e históricas de CPU, GPU, memoria con umbrales de aviso, temperatura con umbrales de aviso, ventiladores, energía, red y disco">
      <p>Gráficas en directo e historial minuto a minuto (1 hora, 24 horas o 7 días) para CPU (núcleos de rendimiento y eficiencia), GPU, presión de memoria, temperaturas, ventiladores, energía, batería, disco y rendimiento de red, con líneas de aviso para memoria y calor.</p>
    </td>
    <td width="50%" valign="top">
      <h4>Revisión de estado</h4>
      <img src="docs/images/health.png" alt="Vista Revisión de estado mostrando una puntuación de 96, notas de deducción por swap y tiempo encendido, estadísticas de 24 horas, gráfica de espacio libre del disco de arranque y comprobaciones de Ajustes de seguridad">
      <p>Evalúa el historial reciente del sistema, el espacio libre en disco y los ítems en segundo plano, explicando cada deducción. Incluye una comprobación de solo lectura para Gatekeeper, FileVault, el firewall, la Protección de la Integridad del Sistema (SIP), las actualizaciones automáticas de seguridad y XProtect.</p>
    </td>
  </tr>
  <tr>
    <td colspan="2" valign="top">
      <h4>Análisis del disco</h4>
      <img src="docs/images/disk.png" alt="Vista Análisis del disco mostrando un gráfico solar de /Users/alex junto a las carpetas principales y el área de destino del Recolector">
      <p>Gráfico solar y mapa de árbol interactivos (haz clic en cualquier carpeta para entrar), archivos más grandes con filtros de tipo y antigüedad, detección de duplicados que respeta clones APFS y enlaces duros, seguimiento de crecimiento entre análisis y sugerencias de espacio para archivos grandes sin usar y carpetas infladas. Arrastra ítems al Recolector para moverlos a la Papelera de una sola vez.</p>
    </td>
  </tr>
</table>

**Diagnóstico de cables** lee cada puerto USB-C y Thunderbolt, los valores e-marker del propio cable y lo que hay conectado en cada puerto; los dispositivos se agrupan por puerto, así que un dispositivo de un puerto nunca aparece bajo otro:

<p align="center">
  <img src="docs/images/cable.png" alt="Vista Cable: el puerto 2 con una base USB4 y su cable e-marker de 240 W, el puerto 5 con el concentrador USB 2 de la base y tres dispositivos, el teclado del puerto 6 en su propia rama del árbol de dispositivos USB, además de un dispositivo Thunderbolt y una pantalla 5K">
</p>

### Qué más incluye

| Área | Detalles |
|---|---|
| **Control de ventiladores** | Automático, RPM fijas o curvas de temperatura (Silencioso, Equilibrado, Rendimiento, Personalizado), modo «solo subir», límites de seguridad estrictos y perfiles que cambian según la app en ejecución o la fuente de alimentación. |
| **Limpiador de cachés y basura** | Reglas declarativas de limpieza con vista previa obligatoria: las cachés de bajo riesgo se eliminan directamente, mientras que los ítems de riesgo medio y alto van a la Papelera. Incluye rutas protegidas, lista de exclusiones, registro de operaciones, tareas de mantenimiento, limpieza de artefactos de compilación de proyectos y limpieza automática programada. |
| **Desinstalador de apps** | Rastrea restos mediante IDs de paquete, helpers incrustados, permisos, metadatos de contenedores, propietarios de `launchd`, listas zap de Homebrew y reglas por app. Las coincidencias solo por nombre se marcan para revisión y también se pueden buscar restos de apps ya eliminadas. |
| **Ítems de inicio** | Activa, desactiva o elimina Launch Agents de usuario e inspecciona agentes de todos los usuarios y daemons del sistema con las apps propietarias y entradas rotas marcadas. |
| **Actualizaciones de Homebrew** | Revisa y actualiza casks y apps de Homebrew directamente dentro de MacHelper. |
| **Avisos** | Notificaciones configurables por temperatura alta de la CPU, presión de memoria crítica y poco espacio en disco. |
| **Ajustes** | Ajusta al detalle Finder (cortar/pegar, nuevo archivo, abrir Terminal), acciones al hacer clic en el Dock, botones de ventana y menú de selector, restauración con ⌘Tab, protección del atajo de salir, botones de Mission Control y atajos de teclado y multimedia. |
| **Diagnóstico de cable** | Decodificación de solo lectura de potencia y velocidad de cables USB-C, actividad de puertos, árbol de dispositivos USB/Thunderbolt, enlaces de pantalla y límites de carga. |
| **Historial opcional** | El historial de procesos, sensores y núcleos está desactivado por defecto. El historial de procesos registra solo nombre, CPU y memoria (sin rutas, argumentos ni nombres de usuario), con retención de 1 a 30 días. |
| **El slime** | La mascota refleja el estado del Mac (azul, amarillo, rojo), reacciona a clics, puntero, arrastre, calor y limpiezas completadas, y respeta Reducir movimiento y VoiceOver. |
| **Temas y materiales** | Apariencia Clara, Oscura o Sistema; materiales de superficie Sólido, Esmerilado o Liquid Glass; preajustes Instrument y Pixel Retro; importación de temas de VS Code; legibilidad verificada por contraste en todas las superficies. |
| **Idiomas** | Seis idiomas de interfaz: inglés, chino tradicional, chino simplificado, japonés, coreano y español. Se configura independientemente de macOS en **Ajustes → General → Idioma**. |

## Privacidad

- **Local primero.** Todo lo que MacHelper mide, analiza y guarda permanece en tu Mac. No hay cuentas, ni sincronización en la nube, ni rastreo en segundo plano.
- **Sin telemetría en esta versión.** Actualmente no existe ningún receptor de telemetría, esta versión no envía estadísticas de uso ni diagnósticos y no hay ningún interruptor de telemetría en Ajustes. El código fuente incluye un módulo de telemetría anónima (`Sources/Telemetry`), pero no está habilitado (`MHTelemetryEndpointURL` está vacío). Si alguna vez se añade en el futuro, estará desactivado por defecto y se anunciará en las notas de la versión.
- **Conexiones de red.** MacHelper consulta el appcast de Sparkle en GitHub Pages (`https://smile-minecraft.github.io/MacHelper/appcast.xml`) cada 4 horas por defecto; puedes desactivarlo en **Ajustes → General → Buscar actualizaciones automáticamente**. El resto de la actividad de red ocurre solo cuando tú la inicias: descargar una actualización y sus notas de versión, ejecutar acciones de actualización/desinstalación de Homebrew (a través de `brew`) o abrir enlaces como `brew.sh` y **Ayuda → Report a Problem…**.

## Primer inicio

En el primer inicio, MacHelper abre una **Guía de bienvenida** de 6 pasos (que puede volver a reproducirse en cualquier momento desde **Ayuda → Guía de bienvenida…**) que cubre preferencias, **Acceso total al disco** opcional, **el Helper** y **skills para agentes de IA**. Todas las demás funciones trabajan sin conceder permisos opcionales:

1. **Acceso total al disco** permite que el análisis de disco y la limpieza inspeccionen ubicaciones protegidas como las descargas de Mail y cachés de otras apps. Activa MacHelper en **Ajustes del Sistema → Privacidad y seguridad → Acceso total al disco**; la guía detecta el cambio automáticamente. Las carpetas protegidas por la Protección de la Integridad del Sistema (SIP) siguen siendo ilegibles y se listan aparte.
2. **El Helper** es un daemon ligero con privilegios de root usado para el control de ventiladores, limpieza de cachés y registros del sistema, ítems en segundo plano del sistema y uso de procesos del sistema. La guía lo instala, abre **Ajustes del Sistema → General → Ítems de inicio y extensiones** para tu aprobación y verifica que responde. Se verifica la firma de código de cada llamante. Si está desactivado, **Configurar Helper…** en la parte inferior de la barra lateral vuelve a abrir la configuración del Helper.
3. **Skills para agentes de IA** pueden instalarse para los agentes detectados (como Claude Code y Codex) directamente desde la guía sin sobrescribir archivos `SKILL.md` personalizados existentes.

## Línea de comandos

MacHelper incluye la CLI `machelper` (enlazada automáticamente por Homebrew). Todos los comandos admiten `--json` y los comandos que modifican muestran una vista previa por defecto. Ejecuta `machelper guide` para ver un resumen o `machelper <comando> --help` para ver sus opciones.

```sh
machelper report --json                 # informe completo de diagnóstico anonimizado
machelper status --json                 # instantánea en vivo de hardware, térmicas, ventiladores y batería
machelper cable --json                  # cables USB-C, puertos, árbol de dispositivos, pantallas y carga
machelper cable charging                # diagnóstico de carga legible
machelper clean                         # vista previa de lo que se limpiaría
machelper clean --max-risk low --yes    # limpiar solo ítems de bajo riesgo
```

`machelper cable` es de solo lectura y no necesita permisos de administrador. Decodifica los VDO e-marker SOP' para obtener la potencia y velocidad del cable, lista la actividad de los puertos USB-C y el árbol de dispositivos USB/Thunderbolt, informa sobre enlaces de pantalla y explica los límites de carga (los Macs de escritorio informan el diagnóstico de carga como no aplicable). Consulta [Sources/Cable/README.md](Sources/Cable/README.md) para ver la disposición de bits VDO y notas sobre el esquema JSON.

## Úsalo con agentes de IA

Cuando pides a un asistente de IA (Claude Code, Codex, OpenCode y herramientas similares) por qué tu Mac va lento o caliente, qué está llenando tu disco o cómo limpiar `node_modules` y restos de Xcode, `machelper` le proporciona una interfaz estructurada y segura.

- **Diagnóstico anonimizado en una sola llamada (`machelper report`).** Ejecuta `machelper report --json` (o `machelper report --format markdown`) para recopilar información de hardware, métricas en vivo, puntuación de salud, uso de almacenamiento, comprobaciones de seguridad, vistas previas de limpieza e ítems de inicio en una sola llamada. Los nombres de usuario, rutas personales, nombres de host, IPs y direcciones MAC se censuran por defecto, y la salida JSON incluye `suggestedActions` y `availableTools` para que los agentes encadenen comandos posteriores.
- **Seguridad con vista previa primero.** Los comandos que modifican solo previsualizan y no cambian nada hasta pasar `--yes`. Los elementos eliminados van a la Papelera salvo que se especifique `--permanent`, y las rutas protegidas (Llaveros, Mail, Fotos, `~/.ssh`, `~/Documents`, …) no se pueden eliminar.
- **JSON predecible.** `--json` funciona en todos los comandos con un campo `schemaVersion`, códigos de salida predecibles y `machelper --experimental-dump-help` para obtener el árbol completo de comandos.
- **Skills integradas para agentes.** Ejecuta `machelper skill install claude` o `machelper skill install codex` (también disponible en Ajustes) para instalar un `SKILL.md` que indica al agente inspeccionar y previsualizar primero, y preguntar antes de cambiar nada.

```sh
brew install --cask smile-minecraft/tap/machelper
machelper guide                          # guía que un agente debe leer primero
machelper report --json                  # informe de diagnóstico anonimizado + suggestedActions
machelper insights ~ --json              # archivos grandes sin usar y carpetas infladas
machelper clean --json                   # vista previa de limpieza; confirmar con el usuario antes de --yes
```

Un índice adaptado para modelos de lenguaje se encuentra en [llms.txt](llms.txt).

## Compatibilidad

MacHelper sigue en `0.x`, por lo que los campos de salida de la CLI y los formatos de copia de seguridad pueden cambiar entre versiones menores.

A partir de `1.0`, el proyecto se compromete a:

- **Salida JSON de la CLI:** dentro del mismo `schemaVersion`, los campos solo se añaden; nunca se eliminan ni se renombran.
- **Copias de seguridad de ajustes:** las versiones más nuevas podrán importar copias de seguridad exportadas por versiones anteriores.

## Preguntas frecuentes

**¿Existe una alternativa gratuita y de código abierto a CleanMyMac o iStat Menus?**
Sí. MacHelper tiene licencia MIT y combina limpieza, monitor del sistema en la barra de menús, control de ventiladores, análisis de disco y desinstalación de apps en una sola app nativa, sin cuentas ni suscripciones.

**¿Cómo controlo la velocidad de los ventiladores en un Mac?**
Instala MacHelper y configura su Helper (guiado en el primer inicio). Después podrás usar los ventiladores en automático, a RPM fijas o con una curva de temperatura personalizada con límites de seguridad estrictos y perfiles automáticos por app o fuente de alimentación.

**¿Cómo obtengo un informe seguro del sistema para un asistente de IA sin filtrar información personal?**
Ejecuta `machelper report --json` (o `--format markdown`). Recopila hardware, métricas, puntuación de salud, almacenamiento, comprobaciones de seguridad, vistas previas de limpieza e ítems de inicio de una sola vez mientras censura automáticamente nombres de usuario, rutas, nombres de host, IPs y direcciones MAC.

**¿Cómo libero espacio en disco en un Mac desde la terminal?**
Instala mediante `brew install --cask smile-minecraft/tap/machelper`, ejecuta `machelper clean` para previsualizar y `machelper clean --max-risk low --yes` para limpiar cachés de bajo riesgo. Usa `machelper insights ~` para encontrar archivos grandes sin usar o carpetas infladas y `machelper purge --path ~/Developer` para eliminar carpetas de compilación como `node_modules`, `target` y `.build`.

**¿Cómo desinstalo por completo una app de Mac y sus archivos residuales?**
Ejecuta `machelper uninstall "Nombre de la app"` para previsualizar preferencias, cachés, contenedores, agentes de inicio y coincidencias zap de Homebrew, y luego añade `--yes` para moverlos a la Papelera. Ejecuta `machelper uninstall --orphans` para localizar restos de apps ya eliminadas.

**¿Funciona en Macs Intel o en macOS más antiguo?**
MacHelper se publica como compilación universal para macOS 14 o posterior, por lo que se instala en Macs Intel, pero el desarrollador no tiene un Mac Intel y nunca lo ha probado en hardware Intel real. Trata el soporte Intel como experimental; Apple Silicon es la plataforma principal y probada. En Macs Intel, el control de ventiladores está desactivado por defecto: abre la ventana **Ventiladores** y activa **Experimental fan control** si quieres que MacHelper escriba velocidades de ventilador. El desglose de consumo exclusivo de Apple Silicon (por raíl de CPU, GPU y memoria) no está disponible en Intel. macOS 13 y anteriores no son compatibles.

**¿Qué datos recopila MacHelper?**
Ninguno. No hay receptor de telemetría, esta versión no envía estadísticas de uso y no existe un interruptor de telemetría en Ajustes. El código fuente contiene un módulo de telemetría anónima sin habilitar; si se activa en una versión futura, estará desactivado por defecto y se anunciará en las notas de la versión. MacHelper solo se conecta a la red para las comprobaciones de actualización de Sparkle (se pueden desactivar en **Ajustes → General**) y para acciones que tú inicias, como descargar actualizaciones o ejecutar comandos de Homebrew.

## Compilar desde el código fuente

Requisitos: un Mac con macOS 14 o posterior (Apple Silicon está probado; las compilaciones Intel son universales pero sin probar en hardware Intel real), Xcode 26 o posterior y [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). Ejecuta `make` para listar todos los objetivos.

```sh
make setup      # comprueba herramientas, descarga Sparkle, genera MacHelper.xcodeproj
make open       # abre el proyecto en Xcode, luego compila y ejecuta con ⌘R
make run        # o compila una copia Debug en build/ y la abre
make test       # ejecuta las pruebas de paquetes y luego el bundle MacHelperTests de la app
make install    # compilación Release -> /Applications/MacHelper.app y reinicia
```

`make test` ejecuta `scripts/ci/run-tests.sh` (el mismo script que ejecuta CI): `swift test` para paquetes Swift y después `xcodebuild test` para `MacHelperTests` (`Tests/AppTests`) dentro de una copia inerte de la app que no abre ninguna ventana y deja intactas tus preferencias. El script falla si las preferencias de `com.machelper.MacHelper` cambian durante la ejecución, y omite esa comprobación con un aviso mientras tu propia copia de MacHelper esté abierta. Las pruebas de la app se compilan en `build/`. En un checkout fuera del disco de arranque, solo los productos de compilación (la app que se abre) van a `~/Library/Developer/MacHelper/TestProducts`; la siguiente ejecución de las pruebas elimina las carpetas de los checkouts que ya no existen.

Las compilaciones diarias apuntan a `build/` sin modificar `/Applications`. Cierra cualquier copia instalada de MacHelper antes de ejecutar desde `build/`, porque ambas comparten ajustes y datos. Probar cambios del Helper root (control de ventiladores, limpieza del sistema) resulta más sencillo con `make install`. Ejecuta `make project` tras añadir o quitar archivos fuente, o `make run ARGS=--demo-battery` para simular lecturas de batería en Macs de escritorio.

**Perfilado de rendimiento:** MacHelper incluye instrumentación `OSSignposter` en rutas críticas de escaneo, muestreo e interfaz. Ejecuta `scripts/perf/xctrace-profile.sh` para capturar trazas de Instruments desde la línea de comandos.

<details>
<summary><b>Referencia para desarrolladores: configuración local de Xcode, estructura del repositorio, capturas, publicación y traducción</b></summary>

### Anulaciones locales y firma

Las compilaciones usan el Xcode activo de `xcode-select`. Para fijar un Xcode específico solo para este repositorio, crea un archivo `Config/Local.env` ignorado por git:

```sh
DEVELOPER_DIR=/Applications/Xcode-26.2.app/Contents/Developer
```

`Config/Signing.xcconfig` firma de forma ad-hoc por defecto. Para que el registro del Helper sobreviva entre compilaciones, crea un archivo `Config/Local.xcconfig` ignorado por git con tu equipo (un Personal Team gratuito de Apple ID funciona):

```
DEVELOPMENT_TEAM = XXXXXXXXXX
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
```

### Estructura del repositorio

| Ruta | Propósito |
|---|---|
| `App/` | App de barra de menús en SwiftUI/AppKit |
| `Helper/` | Daemon Helper root (escritura de ventiladores, mantenimiento exclusivo de root) |
| `Sources/SMCKit`, `Metrics`, `FanControl` | Acceso al hardware, muestreo, curvas de ventiladores y políticas |
| `Sources/DiskScan` | Escáner rápido `getattrlistbulk`, diseños de gráficos, duplicados y capturas de análisis |
| `Sources/CleanEngine` | Reglas de limpieza, comprobaciones de seguridad, desinstalador, ítems de inicio y limpieza automática |
| `Sources/Storage` | Historial de métricas (GRDB) |
| `Sources/machelper` | La CLI |
| `docs/release-notes/` | Notas de versión traducidas que se muestran en la ventana de actualización |
| `scripts/perf/` | Utilidades de trazado de rendimiento `xctrace-profile.sh` |

### Regenerar las imágenes del README

Ejecuta `make screenshots` (o `MacHelper --snapshot-demo DIR` en compilaciones Debug) para generar capturas sintéticas de `overview`, `monitor`, `health`, `disk`, `cable`, `panel-cpu`, `panel-power` y `menubar.png`, y `--export-mascot-gif FILE` para exportar la animación del slime.

### Publicación

1. Mueve las entradas bajo **Unreleased** en [CHANGELOG.md](CHANGELOG.md) a una nueva sección `## [x.y.z]` (usada para las notas de publicación en GitHub y en la ventana de actualización en inglés).
2. Traduce esa sección a `docs/release-notes/x.y.z/<lang>.md` para `zh-Hant`, `zh-Hans`, `ja`, `ko` y `es`.
3. `scripts/release.sh build x.y.z` — ensayo: pruebas, compilación Release limpia, DMG y zip.
4. `SPARKLE_APPCAST=1 scripts/release.sh prepare x.y.z` — pruebas, compilación con Developer ID, notarización, commit de versión, etiqueta `vx.y.z` y generación de appcast de Sparkle.
5. `scripts/release.sh publish x.y.z` — sube `main` y la etiqueta, crea la publicación en GitHub, actualiza el [tap de Homebrew](https://github.com/smile-minecraft/homebrew-tap) y publica el appcast en GitHub Pages.

CI (`.github/workflows/ci.yml`) ejecuta las pruebas unitarias y una compilación firmada ad-hoc en cada push y pull request.

### Traducción

El inglés es el idioma fuente. Las traducciones residen en String Catalogs: `App/Resources/Localizable.xcstrings`, `Sources/CleanEngine/Localizable.xcstrings` y `Sources/CleanEngine/Rules.xcstrings` (`rule.<id>.title`). Añade un idioma en Xcode o mediante `scripts/l10n/add.py --lang <code>`, y luego ejecuta `scripts/l10n/check.py` tras compilar para verificar que esté completo. Los nuevos idiomas también se registran en `AppLanguage.all` (`App/Main/AppLanguage.swift`), `NOTE_LANGS` (`scripts/sparkle/appcast.sh`) y añaden un README localizado.

</details>

## Informar de problemas

- **Errores y sugerencias:** elige **Ayuda → Report a Problem…** en la app para abrir un issue de GitHub con los datos de versión ya rellenados, o crea uno directamente en [GitHub Issues](https://github.com/smile-minecraft/MacHelper/issues).
- **Vulnerabilidades de seguridad:** no abras un issue público. Usa la función private vulnerability reporting de GitHub en la pestaña **Security** del repositorio. Consulta [SECURITY.md](SECURITY.md) para más detalles.

## Licencia

MIT — consulta [LICENSE](LICENSE).

### Reconocimientos de terceros

MacHelper utiliza [GRDB.swift](https://github.com/groue/GRDB.swift), [Sparkle](https://github.com/sparkle-project/Sparkle), [swift-argument-parser](https://github.com/apple/swift-argument-parser) y la fuente [Cubic 11](App/Resources/Fonts/Cubic_11-OFL.txt) (SIL Open Font License 1.1). Los textos completos de las licencias están disponibles dentro de la app en **Ayuda → Acknowledgements**.
