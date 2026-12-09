# BodegaNube

Evaluación Final Transversal de JVY0101 (Java: Diseño y Construcción de Soluciones nativas en Nube, Duoc UC).

BodegaNube es una plataforma de bodega y despacho para comercios. Recibe ventas de un canal externo, reserva el stock, prepara las órdenes para picking y registra el despacho con su número de seguimiento.

## Entrega EFT

- [Evidencias de las pruebas](docs/eft/README.md)
- [Guía de verificación local](docs/VERIFICACION-EFT.md)
- [GitHub Actions](https://github.com/maxicpa/bodeganube-jvy0101/actions)
- [Despliegue en AWS y Docker Swarm](docs/DESPLIEGUE-EP3.md)

## Microservicios

Cada servicio Spring Boot tiene su propia base de datos PostgreSQL.

| Microservicio | Puerto | Base de datos | Qué hace |
|---|---|---|---|
| `auth-service` | 8081 | `auth_db` | Login con JWT, usuarios (operario o comercio) y comercios |
| `inventario-service` | 8082 | `inventario_db` | Catálogo, stock y reservas por orden |
| `ordenes-service` | 8083 | `ordenes_db` | Webhook de ventas, órdenes y sus estados |
| `picking-service` | 8084 | `picking_db` | Picking, despacho y tracking |

## Cómo funciona

1. El canal externo llama al webhook de Órdenes (`POST /api/webhooks/ventas`). El gateway publica el mensaje en la cola FIFO y responde 202 con un `messageId`. La función consumidora entrega el aviso a Órdenes por una ruta interna.
2. Órdenes crea la orden (si el `externalId` ya existe, no la duplica) y le pide a Inventario que reserve el stock.
   - Si hay stock, la orden queda `DISPONIBLE_PICKING`.
   - Si no hay, queda `SIN_STOCK` y no aparece para el picking.
3. El operario inicia el picking (`EN_PICKING`) y después despacha: se genera el tracking, se descuenta el stock y la orden pasa a `DESPACHADA`.
4. Cada comercio entra con su usuario y ve solo sus órdenes, con su estado y tracking.

Todos los servicios están organizados en capas: `controller`, `service`, `repository` y `model` (más `dto`, `exception` y `config`). El servicio de autenticación firma un JWT y los otros tres lo validan con la misma clave.

## Cómo ejecutarlo

Requisitos del ensayo local en Windows. Docker Desktop con contenedores Linux y PowerShell 7.

```powershell
docker compose up --build -d
docker compose ps
./scripts/prueba-10.ps1
./scripts/verificar-eft.ps1
```

Docker Compose construye los cuatro servicios y levanta PostgreSQL, el gateway, ElasticMQ y el consumidor. El único puerto publicado es `127.0.0.1:8080`. Las compilaciones Maven directas requieren Java 21 y Maven 3.9 o superior.

## Usuarios y datos de prueba

Se crean solos la primera vez que arranca `auth-service` e `inventario-service`.

| Rol | Correo | Contraseña |
|---|---|---|
| Operario | `operario@bodeganube.cl` | `Operario123` |
| Comercio (Tienda Demo, id 1) | `tienda@demo.cl` | `Comercio123` |

Catálogo inicial: `SKU-001` (50 unidades), `SKU-002` (30), `SKU-003` (10) y `SKU-004` (5).

## Colección Postman de EP2

La colección original usa servicios Java locales con sus puertos directos. Para probar EP3 desde el gateway, usa el script de la prueba 10.

Para un entorno EP2 con puertos directos, importa `postman/BodegaNube.postman_collection.json` y ejecuta las carpetas en orden: Autenticación, Inventario, Órdenes y Picking. La colección guarda sola los tokens y los ids, y cada request revisa el código HTTP esperado (200, 201, 202, 204, 400, 401, 403, 404 y 409).

Los webhooks se procesan en segundo plano, así que conviene esperar un segundo antes de consultar las órdenes.

## Endpoints

Todos, salvo los marcados como públicos, necesitan `Authorization: Bearer <token>` (se obtiene en `/api/auth/login`).

**auth-service**

| Método | Ruta | Quién |
|---|---|---|
| POST | `/api/auth/login` | público |
| GET | `/api/auth/me` | cualquier usuario autenticado |
| GET, POST, PUT, DELETE | `/api/comercios`, `/api/comercios/{id}` | operario |
| GET, POST, PUT, DELETE | `/api/usuarios`, `/api/usuarios/{id}` | operario |

**inventario-service**

| Método | Ruta | Quién |
|---|---|---|
| GET | `/api/productos`, `/api/productos/{id}` | cualquier usuario autenticado |
| POST, PUT, DELETE | `/api/productos`, `/api/productos/{id}` | operario |
| POST | `/api/productos/{id}/ajuste-stock` | operario |
| varios | `/internal/reservas/**` | solo otros servicios (`X-Internal-Key`) |

**ordenes-service**

| Método | Ruta | Quién |
|---|---|---|
| POST | `/api/webhooks/ventas` | canal externo (`X-Webhook-Token`), responde 202 |
| GET | `/api/avisos` | operario |
| GET | `/api/ordenes?estado=` | operario ve todas; comercio solo las suyas |
| GET | `/api/ordenes/{id}` | operario; comercio solo si es suya |
| GET | `/api/ordenes/picking` | operario |
| POST, PUT, DELETE | `/api/ordenes`, `/api/ordenes/{id}` | operario |
| POST | `/api/ordenes/{id}/reintentar-reserva` | operario |
| varios | `/internal/ordenes/**` | solo otros servicios |

**picking-service**

| Método | Ruta | Quién |
|---|---|---|
| POST | `/api/despachos` (body: `{"ordenId": 1}`) | operario |
| GET | `/api/despachos`, `/api/despachos/{id}`, `/api/despachos/orden/{ordenId}` | operario |
| PUT | `/api/despachos/{id}` | operario |
| POST | `/api/despachos/{id}/despachar` | operario |
| DELETE | `/api/despachos/{id}` | operario |

Los errores se devuelven en formato `ProblemDetail` (RFC 7807), con un mensaje que explica qué pasó.

## Variables de entorno (opcionales)

| Variable | Valor por defecto |
|---|---|
| `DB_URL`, `DB_USER`, `DB_PASSWORD` | `jdbc:postgresql://localhost:5432/<base>`, `bodega`, `bodega` |
| `JWT_SECRET` | clave de desarrollo (mínimo 32 caracteres; debe ser la misma en los 4 servicios) |
| `INTERNAL_KEY` | clave de las llamadas entre servicios (la misma en los 4) |
| `WEBHOOK_TOKEN` | `webhook-dev-token` |
| `INVENTARIO_URL`, `ORDENES_URL` | `http://localhost:8082`, `http://localhost:8083` |

Los valores por defecto son solo para desarrollo local. `DEMO_OPERARIO_PASSWORD` y `DEMO_COMERCIO_PASSWORD` parametrizan las claves iniciales de las cuentas de demostración.

## Pruebas

Cada servicio tiene pruebas unitarias con JUnit 5 y Mockito. Se ejecutan con `mvn test` o con `mvn verify`. El recorrido [de extremo a extremo](docs/PRUEBA-10.md) y la [prueba CRUD de la EFT](docs/VERIFICACION-EFT.md) se ejecutan en GitHub Actions.

## Trabajo con Git

- `main` contiene la base estable de la EFT.
- `develop` se utiliza para integrar los cambios.
- `feature/eft-evidencias` mantiene el enlace compartido de la EFT. Para cambios nuevos se usan ramas `feature/<tema>`.
- Las etiquetas `ep3` y `eft-base` identifican el código de cada hito.

## Diagrama del sistema

[Ver la arquitectura actualizada desde la Evaluación 1](docs/eft/Arquitectura-BodegaNube.png) · [Fuente editable](docs/eft/Arquitectura-BodegaNube.mmd)
