package cl.bodeganube.ordenes.service;

import cl.bodeganube.ordenes.dto.OrdenResponse;
import cl.bodeganube.ordenes.dto.VentaRequest;
import cl.bodeganube.ordenes.model.AvisoWebhook;
import cl.bodeganube.ordenes.model.EstadoAviso;
import cl.bodeganube.ordenes.repository.AvisoWebhookRepository;
import cl.bodeganube.ordenes.util.Texto;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.scheduling.annotation.Async;
import org.springframework.stereotype.Service;

/** Registra el resultado del procesamiento del aviso y de la reserva. */
@Service
@RequiredArgsConstructor
@Slf4j
public class ProcesadorAvisos {

    private final AvisoWebhookRepository avisoRepo;
    private final OrdenService ordenService;

    @Async
    public void procesar(Long avisoId, VentaRequest req) {
        AvisoWebhook aviso = avisoRepo.findById(avisoId).orElseThrow();
        procesar(aviso, req, false);
    }

    public void procesarDesdeCola(AvisoWebhook aviso, VentaRequest req) {
        if (aviso.getEstado() != EstadoAviso.PROCESADO) {
            procesar(aviso, req, true);
        }
    }

    private void procesar(AvisoWebhook aviso, VentaRequest req, boolean desdeCola) {
        try {
            OrdenResponse orden = desdeCola ? ordenService.crearDesdeCola(req) : ordenService.crear(req);
            aviso.setEstado(EstadoAviso.PROCESADO);
            aviso.setDetalle("Orden " + orden.id() + " con estado " + orden.estado());
        } catch (Exception e) {
            log.error("Error procesando el aviso {}", req.externalId(), e);
            aviso.setEstado(EstadoAviso.ERROR);
            aviso.setDetalle(Texto.truncar(e.getMessage(), 500));
            if (desdeCola) {
                avisoRepo.save(aviso);
                throw e;
            }
        }
        avisoRepo.save(aviso);
    }
}
