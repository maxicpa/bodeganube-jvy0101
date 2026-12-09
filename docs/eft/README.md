# BodegaNube · Evaluación Final Transversal

- [Diagrama de arquitectura para AVA](BodegaNube-Arquitectura.png) y [original editable en Draw.io](BodegaNube-Arquitectura.drawio).
- [Comandos y rutas para la verificación](../VERIFICACION-EFT.md).
- [CRUD y respuestas de error](evidencia/crud-http.json), [pruebas Maven y JAR](evidencia/maven.txt) y [consulta PostgreSQL](evidencia/postgresql.txt).
- [Flujo local](evidencia/flujo-6.json) y corridas Swarm [base](evidencia/swarm/base.json) y [escalada](evidencia/swarm/escalada.json), con [réplicas iniciales](evidencia/swarm/replicas-base.txt) y [escaladas](evidencia/swarm/replicas-escaladas.txt).
- [Validación del workflow y la plantilla AWS](evidencia/validacion-config.txt). La [ejecución AWS histórica](https://github.com/maxicpa/bodeganube-jvy0101/actions/runs/47043034159) corresponde a la EP3. Los resultados de esta revisión corresponden a verificación local.

El ensayo Swarm se ejecutó en un solo nodo. El flujo se verificó con 7 despachos en el escenario base y 13 en el escenario escalado.
