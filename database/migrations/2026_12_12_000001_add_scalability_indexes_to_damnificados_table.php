<?php

declare(strict_types=1);

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

/**
 * Índices de escalabilidad para consultas de alto volumen en damnificados (N° 9).
 *
 * - idx_damnificados_zona_updated: acelera el Padrón filtrado por zona y ordenado por updated_at DESC sin filesort.
 * - idx_damnificados_updated_at: acelera el listado general paginado del Padrón Consolidado.
 * - idx_damnificados_geo: optimiza búsquedas geoespaciales por rango de coordenadas GPS.
 */
return new class extends Migration
{
    public function up(): void
    {
        Schema::table('damnificados', function (Blueprint $table): void {
            $table->index(['zona_id', 'updated_at'], 'idx_damnificados_zona_updated');
            $table->index('updated_at', 'idx_damnificados_updated_at');
            $table->index(['latitud', 'longitud'], 'idx_damnificados_geo');
        });
    }

    public function down(): void
    {
        Schema::table('damnificados', function (Blueprint $table): void {
            $table->dropIndex('idx_damnificados_zona_updated');
            $table->dropIndex('idx_damnificados_updated_at');
            $table->dropIndex('idx_damnificados_geo');
        });
    }
};