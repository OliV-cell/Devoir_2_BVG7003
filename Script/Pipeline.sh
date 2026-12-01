#!/bin/bash
# ==============================================================================
# Pipeline automatisé d'appel et d'annotation de variants (NGS / GBS)
# Ce script enchaîne automatiquement le contrôle de qualité, le démultiplexage,
# le nettoyage, l'alignement, le post-traitement BAM, l'appel de variants (VCF)
# et l'annotation fonctionnelle optionnelle (SnpEff) dans un flux reproductible.
# ==============================================================================

# Mode strict : arrêt immédiat en cas d'erreur (-e), de variable non définie (-u)
# ou d'échec dans un pipe (-o pipefail). nullglob évite les motifs *.fq littéraux.
set -euo pipefail
shopt -s nullglob

# Active l'environnement Conda 'devoir_2' s'il est disponible et pas encore actif
if [[ "${CONDA_DEFAULT_ENV:-}" != "devoir_2" ]] && command -v conda >/dev/null 2>&1; then
    eval "$(conda shell.bash hook)"
    conda activate devoir_2
fi

# Vérification des 4 arguments obligatoires
if (( $# < 4 )); then
    echo "Usage: $0 <lectures.fq.gz> <reference.fa> <barcodes.txt> <sabre> [adaptateur] [base_snpeff]" >&2
    exit 1
fi

# ------------------------------------------------------------------------------
# Détection automatique du nombre de cœurs CPU (multiplateforme)
# Alloue la moitié des cœurs disponibles (minimum 1).
# ------------------------------------------------------------------------------
get_cpu_count() {
    if command -v nproc >/dev/null 2>&1; then
        nproc
    elif command -v sysctl >/dev/null 2>&1; then
        sysctl -n hw.ncpu
    elif [[ -n "${NUMBER_OF_PROCESSORS:-}" ]]; then
        echo "$NUMBER_OF_PROCESSORS"
    else
        echo 1
    fi
}

NB_CPU=$(get_cpu_count)
CPU=$(( NB_CPU / 2 ))
if (( CPU < 1 )); then
    CPU=1
fi

# ------------------------------------------------------------------------------
# Gestion des arguments d'entrée et résolution des chemins relatifs
# Prérequis : activer l'environnement Conda (conda activate devoir_2) avant
# de lancer ce script.
# ------------------------------------------------------------------------------
abs_path() {
    echo "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
}

FASTQ="$(abs_path "$1")"
REF="$(abs_path "$2")"
BARCODES="$(abs_path "$3")"
if [[ -e "$4" ]]; then
    SABRE="$(abs_path "$4")"
else
    SABRE="$4"
fi

# Adaptateur Illumina ($5) et base de données SnpEff optionnelle ($6)
ADAPTER="${5:-AGATCGGAA}"
SNPEFF_DB="${6:-}"

# ------------------------------------------------------------------------------
# Préparation de l'arborescence à la racine du projet
# ------------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

OUTPUT_DIR="${PROJECT_DIR}/output"
DEMUX_DIR="${OUTPUT_DIR}/demux"
TRIMMED_DIR="${OUTPUT_DIR}/trimmed"
SAM_DIR="${OUTPUT_DIR}/sam"
BAM_DIR="${OUTPUT_DIR}/bam"

RESULTS_DIR="${PROJECT_DIR}/results"
QC_RAW_DIR="${RESULTS_DIR}/fastqc_raw"
QC_TRIM_DIR="${RESULTS_DIR}/fastqc_trimmed"
LOG_FILE="${RESULTS_DIR}/pipeline.log"

rm -rf "${OUTPUT_DIR}" "${QC_RAW_DIR}" "${QC_TRIM_DIR}"
mkdir -p "${DEMUX_DIR}" "${TRIMMED_DIR}" "${SAM_DIR}" "${BAM_DIR}" "${QC_RAW_DIR}" "${QC_TRIM_DIR}"

# Enregistrement automatique de toute la sortie (stdout + stderr) dans le log
exec > >(tee "${LOG_FILE}") 2>&1

echo "=============================================="
echo "Démarrage du pipeline : $(date)"
echo "Nombre de CPU détectés : $NB_CPU"
echo "Nombre de CPU utilisés : $CPU"
echo "Fichier FASTQ          : $FASTQ"
echo "Génome de référence    : $REF"
echo "Codes-barres           : $BARCODES"
echo "Adaptateur             : $ADAPTER"
echo "Base SnpEff            : ${SNPEFF_DB:-Aucune (étape 8 ignorée)}"
echo "Journal (log)          : $LOG_FILE"

# ------------------------------------------------------------------------------
# 1. Contrôle de qualité des lectures brutes (FastQC)
# ------------------------------------------------------------------------------
echo "=============================================="
echo "1. Contrôle de qualité sur les lectures brutes (FastQC)"
fastqc -t "$CPU" --outdir "${QC_RAW_DIR}" "$FASTQ"

# ------------------------------------------------------------------------------
# 2. Démultiplexage des codes-barres (Sabre)
# ------------------------------------------------------------------------------
echo "=============================================="
echo "2. Démultiplexage des codes-barres (Sabre)"
(
    cd "${DEMUX_DIR}"
    "$SABRE" se -f "$FASTQ" -b "$BARCODES" -u "${OUTPUT_DIR}/unknown.fq"
)

# ------------------------------------------------------------------------------
# 3. Coupure des adaptateurs et filtrage qualité/longueur (Cutadapt)
# ------------------------------------------------------------------------------
echo "=============================================="
echo "3. Coupure des adaptateurs et filtrage (Cutadapt)"
demux_files=("${DEMUX_DIR}"/*.fq "${DEMUX_DIR}"/*.fastq)
if (( ${#demux_files[@]} == 0 )); then
    echo "Erreur : aucun fichier .fq ou .fastq généré dans ${DEMUX_DIR}" >&2
    exit 1
fi

for file in "${demux_files[@]}"; do
    sample="$(basename "$file")"
    sample="${sample%.*}"
    cutadapt -j "$CPU" -a "$ADAPTER" -q 20 -m 50 -o "${TRIMMED_DIR}/${sample}.fastq" "$file"
done

# ------------------------------------------------------------------------------
# 4. Contrôle de qualité après découpage (FastQC)
# ------------------------------------------------------------------------------
echo "=============================================="
echo "4. Contrôle de qualité sur les lectures nettoyées (FastQC)"
fastqc -t "$CPU" --outdir "${QC_TRIM_DIR}" "${TRIMMED_DIR}"/*.fastq

# ------------------------------------------------------------------------------
# 5. Indexation du génome de référence et alignement des lectures (BWA)
# ------------------------------------------------------------------------------
echo "=============================================="
echo "5. Indexation du génome de référence et alignement (BWA)"
if [[ ! -f "${REF}.bwt" ]]; then
    bwa index "$REF"
fi

echo "Mapping des lectures..."
for file in "${TRIMMED_DIR}"/*.fastq; do
    sample="$(basename "$file" .fastq)"
    bwa mem -t "$CPU" "$REF" "$file" > "${SAM_DIR}/${sample}.sam"
done

# ------------------------------------------------------------------------------
# 6. Conversion SAM -> BAM, tri par coordonnées et indexation (SAMtools)
# Note GBS : le retrait des duplicats PCR est volontairement omis.
# ------------------------------------------------------------------------------
echo "=============================================="
echo "6. Conversion SAM vers BAM, tri et indexation (SAMtools)"
for file in "${SAM_DIR}"/*.sam; do
    sample="$(basename "$file" .sam)"
    samtools view -@ "$CPU" -bS "$file" -o "${BAM_DIR}/${sample}.bam"
    samtools sort -@ "$CPU" "${BAM_DIR}/${sample}.bam" -o "${BAM_DIR}/${sample}.sort.bam"
    samtools index "${BAM_DIR}/${sample}.sort.bam"
done

# ------------------------------------------------------------------------------
# 7. Appel de variants (BCFtools)
# ------------------------------------------------------------------------------
echo "=============================================="
echo "7. Appel de variants (BCFtools)"
bcftools mpileup -Ob -f "$REF" -o "${OUTPUT_DIR}/variants.bcf" "${BAM_DIR}"/*.sort.bam
bcftools call -mv -Ov -o "${RESULTS_DIR}/variants.vcf" "${OUTPUT_DIR}/variants.bcf"

# ------------------------------------------------------------------------------
# 8. Annotation fonctionnelle des variants (SnpEff - Bonus)
# ------------------------------------------------------------------------------
if [[ -n "$SNPEFF_DB" ]]; then
    echo "=============================================="
    echo "8. Annotation fonctionnelle des variants (SnpEff)"
    if command -v snpEff >/dev/null 2>&1; then
        SNPEFF_BIN="snpEff"
    elif command -v snpeff >/dev/null 2>&1; then
        SNPEFF_BIN="snpeff"
    else
        echo "Erreur : exécutable snpEff/snpeff introuvable dans le PATH." >&2
        exit 1
    fi
    "$SNPEFF_BIN" download "$SNPEFF_DB"
    "$SNPEFF_BIN" -stats "${RESULTS_DIR}/snpeff.html" "$SNPEFF_DB" "${RESULTS_DIR}/variants.vcf" > "${RESULTS_DIR}/variants.ann.vcf"
else
    echo "=============================================="
    echo "8. Annotation fonctionnelle (SnpEff) : ignorée (aucune base fournie en \$6)"
fi

echo "=============================================="
echo "Pipeline terminé avec succès : $(date)"
echo "  Fichiers intermédiaires : ${OUTPUT_DIR}"
echo "  Résultats importants    : ${RESULTS_DIR}"
echo "  Fichier journal (log)   : ${LOG_FILE}"
