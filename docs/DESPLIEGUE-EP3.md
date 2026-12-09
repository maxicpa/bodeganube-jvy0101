# Despliegue EP3 en AWS

```mermaid
flowchart LR
    canal["Canal externo"] --> api["API Gateway"]
    usuarios["Comercio y operario"] --> api
    api -->|Webhook| productor["Lambda productora"]
    productor --> cola["SQS FIFO"]
    cola --> consumidor["Lambda consumidora"]
    cola -.-> dlq["Cola de fallos"]
    api -->|"Operaciones con JWT"| proxy["Lambda proxy"]
    subgraph swarm["Docker Swarm"]
        relay["Gateway privado"] --> servicios["Auth · Inventario · Órdenes · Picking"]
        servicios --> db["PostgreSQL · cuatro bases lógicas"]
    end
    consumidor -->|"Callback interno"| relay
    proxy --> relay
```

FIFO usa un grupo por externalId para serializar entregas de la misma venta y procesar ventas distintas en paralelo. Órdenes conserva la unicidad del aviso y de la orden en PostgreSQL. Si Inventario falla temporalmente, la reserva pendiente se retoma con el mismo ID. SQS vuelve a entregar el mensaje y usa una cola de fallos tras cuatro recepciones. El consumidor admite hasta cinco invocaciones simultáneas para moderar la carga sobre PostgreSQL.

## Infraestructura previa

- Prepara una VPC con subredes accesibles por las Lambdas y las instancias Linux de Swarm. Instala Docker Engine y SSM Agent en el manager. Registra el manager en Systems Manager con un perfil de instancia que incluya AmazonSSMManagedInstanceCore. Los hosts deben poder llegar a SSM y descargar imágenes de GHCR y Docker Hub.
- Permite TCP 8080 en el manager solo desde el grupo de seguridad de Lambda. Permite entre nodos TCP 2377, TCP/UDP 7946 y UDP 4789. Los puertos de PostgreSQL y Java quedan en la red overlay.
- En el manager, crea /etc/bodeganube.env con permisos 0600 y sintaxis shell. Define DB_PASSWORD, JWT_SECRET (mínimo 32 bytes), INTERNAL_KEY, WEBHOOK_TOKEN, DEMO_OPERARIO_PASSWORD y DEMO_COMERCIO_PASSWORD. Usa valores propios y comillas simples para los valores. Las claves demo se aplican al inicializar una base vacía.
- En AWS Academy, comprueba que el rol LabRole esté disponible en la cuenta del laboratorio. La plantilla resuelve su ARN con la cuenta y partición del despliegue. La sesión temporal de AWS Academy debe tener permisos para SAM/CloudFormation, los artefactos y el manager gestionado por SSM.

## Inicializar Swarm

En el manager, con el repositorio y la IP privada de ese nodo:

    bash scripts/iniciar-swarm.sh IP_PRIVADA_MANAGER
    docker swarm join-token worker
    docker swarm join-token manager
    docker node ls

Ejecuta el comando con el token de worker en una segunda máquina. Si agregas managers, usa el token de manager en los nodos administrativos. Tres managers permiten conservar quórum cuando falla uno. La etiqueta bodeganube_db=true fija PostgreSQL al nodo que conserva su volumen. Las réplicas de las aplicaciones comparten el estado persistente. El volumen local hace que la base de este laboratorio dependa de su nodo.

## Activar CI/CD

Configura en GitHub Actions AWS_REGION, SWARM_INSTANCE_ID, SWARM_ORIGIN (por ejemplo http://10.0.1.15:8080), LAMBDA_SUBNET_IDS y LAMBDA_SECURITY_GROUP_IDS (IDs separados por comas). Carga las credenciales temporales de AWS Academy en AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY y AWS_SESSION_TOKEN como secretos del repositorio. Actualízalos al abrir una sesión nueva. WEBHOOK_TOKEN, INTERNAL_KEY, DEMO_OPERARIO_PASSWORD y DEMO_COMERCIO_PASSWORD deben coincidir con los valores del manager.

El workflow ejecuta pruebas Maven, levanta el entorno local, ejecuta la prueba 10 y guarda el JSON. Con el rol AWS configurado en main, publica cinco imágenes con el SHA del commit, provisiona API Gateway/SQS/Lambda con SAM, despliega por SSM y prueba la URL pública. Haz visibles las cinco imágenes de GHCR para que los nodos puedan descargarlas. Para imágenes privadas, autentica el registry en el manager y agrega --with-registry-auth al despliegue. Si es la primera publicación, vuelve a ejecutar el job de despliegue después de ajustar la visibilidad.

Para desplegar el stack directamente en el manager, exporta el entorno anterior, define IMAGE_REPO como ghcr.io/propietario/repositorio en minúsculas e IMAGE_TAG como el SHA publicado. Ejecuta bash scripts/desplegar-swarm.sh.

## Validar y grabar

Consulta los outputs de CloudFormation y ejecuta la [Prueba 10](PRUEBA-10.md). Muestra los servicios en docker stack services bodeganube, la cola y su DLQ en SQS, los eventos correlacionados en CloudWatch Logs y el resultado visible por API Gateway. El gateway publica el inicio de sesión y el webhook protegido por token de canal. Las demás operaciones requieren Bearer y los microservicios verifican firma JWT y rol. El callback de Lambda usa la red privada y X-Internal-Key.
