MacHelper unifica los gráficos de actividad y capacidad de **Disco**, convierte el **Historial de consumo** en vivo en un gráfico de áreas apiladas, suaviza la apertura del menú emergente y el cambio de pestañas, acelera el arranque de las tasas por app en **Red** y **Disco**, y elimina los parpadeos y saltos de diseño en **Optimizar** y **Desinstalar**.

### Monitor y barra de menús
- Sustituye el gráfico simétrico de lectura/escritura en **Disco** por el gráfico de tendencias compartido (`PanelTrendChart`) con curvas monótonas, ejes, cuadrículas, selector de rango y lectura al pasar el cursor, y alinea la tipografía, posición de ejes y estilo de área del gráfico de **Historial de capacidad del disco**.
- Muestra el **Historial de consumo** en vivo como un gráfico de áreas apiladas (**CPU**, **GPU** y **Resto del sistema**), mostrando los valores por banda y el total (**Sistema** o **Medido**) al pasar el cursor.
- Mide el tamaño de la ventana emergente de la barra de menús antes de mostrarla para evitar cambios de tamaño a mitad de la animación, usa transiciones sin solapamiento entre pestañas, conserva los modelos de **Disco** y **Red** al cambiar de pestaña para evitar destellos de esqueletos, ajusta el cursor de los gráficos a las muestras y desactiva la animación del popover cuando **Reducir movimiento** está activo.
- Acelera el inicio del tráfico de **Red** y **Disco** por aplicación pasando `-n` a `nettop` (omitir DNS inverso), evitando consultar nombres de procesos sin actividad y realizando el primer muestreo de tasa tras un breve calentamiento de ~400–450 ms.
- Actualiza la terminología de puertos USB-C y Thunderbolt en chino simplificado y tradicional en **Cable**.

### Optimizar y Desinstalar
- Reemplaza el contenedor `GeometryReader` + `ScrollView` de `ScrollingCenter` por `ViewThatFits`, evitando que las barras de desplazamiento parpadeen durante la transición de entrada en **Optimizar**, y limita el campo de búsqueda de la barra de herramientas al estado listo para que no destelle en la pantalla inicial.
- Reemplaza `HSplitView` en **Desinstalar** por una división fija con línea fina coherente con **Optimizar** y **Ítems de inicio** para eliminar saltos de ancho, fija el encabezado de detalle a ancho completo, traslada los cambios de carga/plan y **Restos** a transiciones con fundido de opacidad e inicia el estado de carga de forma síncrona al seleccionar una app ignorando selecciones repetidas.

### Fiabilidad y pruebas
- Añade pruebas unitarias automatizadas para contratos de `Motion`, invariantes de animación de la mascota, transiciones fuera de pantalla y gráficos apilados, integra las pruebas de la app en `make test` y CI, y aísla las pruebas dependientes de hardware real bajo `MACHELPER_LIVE_TESTS`.
