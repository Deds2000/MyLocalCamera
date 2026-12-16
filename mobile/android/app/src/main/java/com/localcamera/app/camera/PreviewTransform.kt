package com.localcamera.app.camera

/**
 * Transformação da prévia do celular (F7-T03, P5) — mesma composição do PC
 * (`compose::total_rotation`): giro horário total = rotação do sensor + giro do
 * usuário (STATE `presentation.rotation.<câmera ativa>`), depois o espelho
 * horizontal no quadro já girado (`scaleX = -1` na view).
 */
object PreviewTransform {

    /** Giro horário total em graus (0/90/180/270). Entradas fora de múltiplos de 90 são normalizadas. */
    fun totalRotation(sensorDegrees: Int, userDegrees: Int): Int =
        (((sensorDegrees + userDegrees) % 360) + 360) % 360

    /** Giro do usuário aceito (0/90/180/270); qualquer outro valor vira 0. */
    fun sanitizeUser(degrees: Int): Int = if (degrees in USER_VALUES) degrees else 0

    /** 90/270 deixam a imagem em retrato: o ajuste na view é FIT_CENTER (sem esticar). */
    fun swapsAxes(totalDegrees: Int): Boolean = totalDegrees % 180 != 0

    private val USER_VALUES = setOf(0, 90, 180, 270)
}
