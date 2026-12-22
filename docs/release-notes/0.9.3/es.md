MacHelper ahora devuelve los ventiladores al control del sistema y limpia el helper al eliminar la app, oculta el interruptor de telemetría cuando no hay servidor de destino, añade «Informar de un problema…» y «Licencias de terceros» al menú Ayuda, evita ejecuciones simultáneas de la limpieza automática, incorpora diagnósticos locales de memoria para una investigación en curso y asegura los tiempos de espera de `system_profiler`.

### Helper y ventiladores
- **Cierre limpio del helper al eliminar la app**: Cuando se elimina la app, el helper devuelve los ventiladores al control automático del sistema, borra sus propios ajustes de ventilador y se cierra. Solo actúa tras al menos 5 comprobaciones consecutivas (una por minuto) sin encontrar la app y al menos 5 minutos transcurridos. Si la app está en un disco externo sin montar se conservan los ajustes, y si no puede confirmar que los ventiladores han vuelto al control automático no borra la configuración y lo reintenta en la siguiente comprobación. Antes, al enviar la app a la Papelera, el helper podía seguir controlando los ventiladores hasta reiniciar el Mac.
- **Limpieza completa con Homebrew zap**: `brew uninstall --zap` ahora también elimina `/Library/Application Support/MacHelper`.

### Privacidad y ayuda
- **Interruptor de telemetría oculto sin punto de envío**: Esta versión no tiene servidor para recibir telemetría, por lo que activar el interruptor en Ajustes tampoco enviaba nada antes. Cuando no hay ninguna dirección configurada, el interruptor deja de mostrarse y no se encola ningún evento. El texto de la guía inicial también se ha corregido en consecuencia.
- **Informar de un problema…**: Añadido al menú Ayuda. Abre la página de incidencias de GitHub rellenando únicamente la versión de la app, el número de compilación, la versión de macOS y la familia de chip, sin ningún otro dato.
- **Licencias de terceros**: Añadido al menú Ayuda para consultar dentro de la app el texto completo de las licencias de GRDB, Sparkle, swift-argument-parser y la tipografía Cubic 11.
- **Política de seguridad y plantillas**: Se han añadido `SECURITY.md` y plantillas para incidencias de GitHub.

### Limpieza
- **Una sola limpieza automática a la vez**: Si varios procesos disparan la limpieza automática al mismo tiempo (la programación en segundo plano, la CLI y «Ejecutar ahora» en la app), ahora se ejecuta como máximo una vez.
- **Liberación de un objeto tras ejecutar herramientas externas**: Se libera un pequeño objeto que antes quedaba en memoria después de cada ejecución de una herramienta externa.
- **Lista de carpetas protegidas mantenida en el proyecto**: La lista de carpetas del sistema en `~/Library` que omite el escaneo de restos al desinstalar ahora se mantiene en este proyecto y se completa con los directorios presentes en el macOS actual. Todas las carpetas de Apple que ya estaban protegidas se conservan.

### Diagnósticos de memoria
- **Informes locales de crecimiento de memoria**: Cuando el uso de memoria de la app crece de forma anómala (un aumento sostenido de al menos 200 MB en 45 minutos, o al superar 1,5 GB y en cada duplicación posterior), MacHelper guarda un archivo `memory-<UTC>.json` en `~/Library/Logs/MacHelper/`, conservando como máximo 10 archivos. Los informes se quedan únicamente en el equipo y excluyen rutas, nombres de usuario, nombres de host, títulos de ventana y listas de procesos. Sirven para investigar un pico de memoria observado anteriormente; la causa aún no se ha encontrado y esta versión no lo soluciona.

### Monitorización
- **Tiempos de espera fiables en `system_profiler`**: El tiempo de espera de `system_profiler` ya no se ve afectado si el grupo de subprocesos en segundo plano del sistema está saturado, de modo que la lectura de información de accesorios no excede su límite.

### Calidad
- **Comprobaciones de CI y publicación**: CI ahora ejecuta las pruebas de paquetes en macOS 15 (Apple Silicon e Intel) y una comprobación de traducciones completas; antes de cada versión se revisan CI, la batería completa de pruebas y las traducciones.
