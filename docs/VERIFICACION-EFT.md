# Verificación de BodegaNube

## API y datos

En el entorno local, con Docker Desktop y PowerShell 7:

~~~powershell
docker compose up --build -d
docker compose ps
./scripts/verificar-eft.ps1
./scripts/prueba-10.ps1 -Carga 6
docker compose exec -T postgres psql -U bodega -d inventario_db -c "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public' ORDER BY table_name;"
~~~

El script de la EFT guarda un JSON con el caso de prueba, método, ruta y código HTTP. Registra alta, lectura independiente, edición, comprobación de persistencia y baja de un producto nuevo. También comprueba los errores 400, 401, 403, 404 y 409. Se sirve de las mismas rutas y roles que usa la aplicación.

Trazabilidad en el código:

| Paso | Archivo o clase |
| --- | --- |
| Ruta REST, validación del cuerpo y rol | inventario-service → controller → ProductoController |
| Reglas, transacciones y DTO de respuesta | inventario-service → service → ProductoService |
| Acceso relacional | inventario-service → repository → ProductoRepository |
| Mapeo cabecera e ítems | ordenes-service → model → Orden y OrdenItem |
| Mapeo de reservas y productos | inventario-service → model → Reserva, ReservaItem y Producto |
| Dependencias y conexión | pom.xml y src/main/resources/application.properties de cada servicio, con DB_URL, DB_USER y DB_PASSWORD |

## Maven, imagen y Swarm

~~~powershell
mvn -B -ntp -f inventario-service/pom.xml clean verify
Get-ChildItem inventario-service/target/*.jar
docker compose build inventario-service
docker compose images inventario-service
./scripts/prueba-10-swarm.ps1
~~~

Java 21 y Maven son necesarios para la verificación directa. El Dockerfile usa Maven en su primera etapa y empaqueta el JAR en la imagen final con JRE. El script de Swarm requiere PowerShell 7.4 y usa un único nodo local para demostrar réplicas y carga. Para incorporar un worker en otra máquina, sigue [la guía de despliegue](DESPLIEGUE-EP3.md#inicializar-swarm).

## GitHub y AWS Academy

El flujo publicado de la EP3 tiene una [ejecución histórica exitosa](https://github.com/maxicpa/bodeganube-jvy0101/actions/runs/47043034159). Para comprobar el despliegue de una revisión nueva, actualiza la sesión temporal del laboratorio y los secretos de GitHub. La prueba HTTP de la EFT también acepta una URL HTTPS y toma las contraseñas de las variables de entorno.
