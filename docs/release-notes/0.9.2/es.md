MacHelper corrige tres problemas de la 0.9.1: los escaneos de discos grandes que parecían detenerse en el recuento final, la temperatura de la GPU que no estaba disponible hasta volver a abrir la app y los ratones Logitech conectados por cable que aparecían seis veces en los accesorios. El panel de la barra de menús también usa ahora unos márgenes y espaciados uniformes.

### Análisis de disco
- **Atribución de archivos compartidos más rápida**: La atribución de enlaces duros y clones de APFS calcula la clave de orden de cada archivo una sola vez en lugar de reconstruir dos rutas completas en cada comparación. El resultado es idéntico: 200.000 archivos compartidos pasan de unos 5 s a 0,35 s, y un disco externo con unos 3,5 millones de archivos se escanea en aproximadamente la mitad del tiempo y con mucho menos uso de CPU.
- **El final del escaneo ya no parece bloqueado**: Cuando termina el escáner, mientras se compara con el escaneo anterior, se buscan sugerencias y se guarda el resultado, la página indica que está organizando los resultados y mantiene el recuento final. La capacidad del volumen y el resumen de instantáneas locales (`tmutil`, hasta 15 s) ya no retrasan los resultados: la página aparece primero y la capacidad se completa al llegar. Se puede detener durante este paso.

### Monitorización y accesorios
- **La temperatura de la GPU se recupera sola**: Si la primera detección de los sensores de temperatura SMC fallaba o no encontraba sensores de GPU, ese resultado se mantenía hasta volver a abrir la app. Ahora la app y el registro en segundo plano comparten un mismo origen que reintenta con espera creciente (30 s, duplicando, hasta 5 intentos), omite solo un sensor ilegible y registra los fallos en el registro del sistema (`com.machelper.MacHelper` / `temperature`).
- **Los ratones Logitech por cable aparecen una vez**: Los dispositivos conectados directamente por USB (como el G502 X LIGHTSPEED) responden a HID++ en todos los números de dispositivo, por lo que aparecían seis veces. MacHelper comprueba primero la versión del protocolo HID++ y muestra una sola vez los dispositivos con conexión directa; los receptores Unifying y Bolt siguen mostrando cada dispositivo emparejado.

### Panel de la barra de menús
- **Márgenes uniformes**: Todas las tarjetas del panel usan el mismo relleno de 16 pt, espaciado de 12 pt y estilo de título, y la cabecera, las pestañas, las tarjetas y el pie comparten el mismo borde izquierdo. Los indicadores circulares (CPU, GPU, SSD, memoria) reservan espacio para su trazo y ya no tocan el borde de la tarjeta; su tamaño no cambia.

### Localización
- **Cinco mensajes traducidos**: Los errores al no poder leer los ajustes de alertas o de los ventiladores, cuando falta la regla de la Papelera, cuando no se pueden cargar las reglas de limpieza y cuando un archivo de ajustes es demasiado grande ahora están traducidos al español, japonés, coreano, chino simplificado y chino tradicional.
