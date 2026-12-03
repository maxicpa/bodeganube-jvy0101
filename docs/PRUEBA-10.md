# Prueba 10 · IE15

El script usa un SKU y un identificador nuevos en cada corrida. Sirve para ensayar en Windows y demostrar el flujo en AWS. Cada ejecución exitosa guarda un JSON con IDs de mensajes, órdenes, tracking, tiempos y saldo final.

## Ensayo local en PowerShell 7

Desde la carpeta del proyecto:

    docker compose up --build -d
    docker compose ps
    ./scripts/prueba-10.ps1 -Carga 6
    docker compose logs --tail 60 gateway worker

Espera a que Auth, Inventario, Órdenes y Picking terminen de iniciar. Durante el arranque, el gateway puede responder 502. La prueba usa las cuentas de demostración locales. El gateway escucha en 127.0.0.1:8080. ElasticMQ proporciona la cola FIFO y el worker local ejecuta el mismo handler que Lambda.

Para el segundo escenario, escala el consumidor y Órdenes. Cuando las dos instancias de Órdenes hayan arrancado, repite con más ventas.

    docker compose up -d --scale ordenes-service=2 --scale worker=2
    docker compose ps
    ./scripts/prueba-10.ps1 -Carga 12
    docker compose logs --tail 100 gateway worker

## Qué comprueba

| Escenario | Aserción |
| --- | --- |
| Protección | Órdenes sin JWT devuelve 401. Una ruta interna devuelve 404. El webhook rechaza una solicitud sin token y un JSON incompleto. |
| Venta simple | HTTP 202 con messageId, orden disponible para picking, una unidad reservada, despacho y tracking consultable por el comercio. |
| Ráfaga | Las ventas en paralelo pasan a picking y se despachan con tracking único. El reenvío conserva una sola orden. |
| Sin stock | Venta encolada, orden SIN_STOCK y saldo final de 1 disponible y 0 reservado. Cada aviso queda PROCESADO con su resultado de negocio. |

## Ensayo con Docker Swarm

En Docker Desktop y PowerShell 7.4 o superior, puedes ejecutar las dos corridas en un Swarm de un nodo:

    ./scripts/prueba-10-swarm.ps1

El script despliega el stack en el puerto 8085, ejecuta seis ventas con una réplica de Órdenes y un consumidor, escala ambos a dos y repite con doce ventas. Guarda el estado de las réplicas y los logs de publicación y consumo junto a los JSON. Usa una base temporal y credenciales nuevas para cada corrida. El ensayo local usa ElasticMQ y el handler de Lambda dentro del contenedor worker.

## Ejecución en AWS

Sigue [Despliegue EP3](DESPLIEGUE-EP3.md). Define en tu sesión WEBHOOK_TOKEN, DEMO_OPERARIO_PASSWORD y DEMO_COMERCIO_PASSWORD con los secretos configurados. Ejecuta desde PowerShell 7:

    $url = aws cloudformation describe-stacks --stack-name bodeganube-ep3 --query "Stacks[0].Outputs[?OutputKey=='GatewayUrl'].OutputValue | [0]" --output text
    ./scripts/prueba-10.ps1 -BaseUrl $url -Carga 6

En el manager de Swarm:

    docker service scale bodeganube_ordenes-service=2 bodeganube_inventario-service=2
    docker stack services bodeganube

Cuando ambos servicios marquen 2/2, ejecuta de nuevo con -Carga 12. En CloudWatch Logs, abre los grupos de las funciones ProducerName y ConsumerName que indica el stack. Busca el mismo externalId o messageId en los eventos encolado y consumido. Conserva los JSON y la salida de Swarm. Estas corridas muestran que el flujo sigue respondiendo con otra carga y cantidad de réplicas.
