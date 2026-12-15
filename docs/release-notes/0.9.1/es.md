MacHelper incorpora insignias de cortado en Finder, creación de nuevas carpetas y un diseño reorganizado para las opciones de Tweaks, junto con una revisión integral de estabilidad, seguridad y rendimiento en el control de ventiladores, métricas del sistema, análisis de disco, motor de limpieza, asistente con privilegios, interfaz SwiftUI y CLI.

### Tweaks y Finder
- **Insignia de cortado y aviso de cancelación en Finder**: Los archivos cortados muestran una insignia de tijeras en Finder junto con un breve aviso para cancelar con `Esc`; las insignias obsoletas se limpian al iniciar la app o cambiar de aplicación.
- **Nueva carpeta en Finder**: Crea una carpeta nueva directamente en la ventana activa de Finder desde el menú contextual o mediante un atajo personalizado.
- **Diseño de opciones de Tweaks**: Opciones separadas debajo de cada interruptor con visibilidad condicional, animación de despliegue y grabador de atajos de una sola instancia activa.
- **Canales y Event Tap reforzados**: Rechazo de saltos de revisión anómalos (como `Int64.max`) y rutas del sistema en las notificaciones de insignias, retroceso exponencial ante `tapDisabledByUserInput`, caché de lectura en `TweakStore` por fecha y tamaño, y liberación segura entre hilos en `GlobalHotKey`.

### Hardware, métricas y seguridad de ventiladores
- **Control de ventiladores Fail-Closed**: Caché de límites RPM de hardware y rechazo de escrituras manuales cuando los límites son ilegibles o inválidos en lugar de ajustar a 0 RPM; validación de tamaños SMC (`1...32`), conversiones seguras de enteros y límite de `fanCount` (`0...16`).
- **Liberación fiable y reposo sin bloqueos**: Mantiene el seguimiento de liberaciones fallidas de `setAutomatic` con reintentos progresivos, mueve las esperas de reintento fuera del bloqueo, reduce el sondeo automático en reposo a 10 s y libera ventiladores de forma asíncrona en `willSleep` para no retrasar `IOAllowPowerChange`.
- **Corrección de fugas de puertos Mach y contención de bloqueos**: Caché de `mach_host_self()` en `CPUSampler` y `MemorySampler`, ejecución de `system_profiler` en cola dedicada con límite de 15 s y caché HID, lecturas de `ProcessSampler` y `NetworkDetailsSampler` fuera de bloqueos, y optimización de `Power`, `Disk`, `Temperatures` y `WiFi`.

### Análisis de disco, almacenamiento y limpieza
- **Gráficos de disco y escaneos guardados**: Proyección de instantáneas inmutables de `DiskNode` en el hilo principal antes del diseño Sunburst/Treemap en segundo plano para eliminar carreras con `detachFromTree()`, indicador de carga al restaurar escaneos guardados, caché de `largestFiles` sin filtro y min-heap top-k.
- **Escaneo determinista y recuperación de espacio**: Atribución determinista de enlaces duros/clones APFS, acceso por puntero a `MHDirEntry`, reporte de `ENAMETOOLONG` para nombres largos no APFS, lectura concurrente de pipes en `tmutil` con límite de 15 s y `VACUUM` en `HistoryStore.clear()` para reducir realmente el tamaño del archivo.
- **Refuerzo de limpieza y operaciones con privilegios**: `OperationLog` con escritura atómica `O_APPEND` + `flock`, rotación a 2 MB y lectura desde el final; validación y aislamiento de reglas de usuario; verificación `(dev, ino)` y caché de procesos en `CleanExecutor`; ejecutor compartido con límite estricto; `renameatx_np(RENAME_EXCL)` en `SystemLeftovers`; límites de inclusión en `VSCodeTheme` y telemetría solo por HTTPS.

### Interfaz y estabilidad de la app
- **Menor sobrecarga de redibujado e I/O en hilo principal**: Muestreo compartido del búfer circular, tarjetas de métricas aisladas, puntuación de salud en caché, apertura de base de datos e I/O de grabación en segundo plano, guardado con debounce en `ThemeStore` y caché de apariencia e icono del Dock.
- **Guardas de estado e integridad de copias de seguridad**: Guardas de ejecución única y generación en limpieza de huérfanos, papelera, optimización, autolimpieza, elementos de inicio, ventiladores y cables; lectura en segundo plano con límite de 4 MB en copias de seguridad y propagación de errores de codificación para activar la reversión.

### Línea de comandos e infraestructura
- **Validación y pruebas del CLI**: Prevención de cierres por parámetros numéricos negativos o desbordados, `--json` en los 5 subcomandos restantes, formato de error y `ByteSize` unificados, menor espera en `status`, indicador `truncated` en `report`, fusión al guardar configuraciones y nueva suite `CLITests`.
- **CI, scripts y Launchd**: Permisos mínimos en CI, fallo explícito en `l10n/check.py` sin `.stringsdata`, limpieza mejorada en `release.sh` e `install.sh`, y política `KeepAlive` (`SuccessfulExit: false`) en Helper y MonitorAgent.
