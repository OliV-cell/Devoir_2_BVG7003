#!/bin/bash
# ==============================================================================
# Pipeline automatisé d'appel et d'annotation de variants (NGS / GBS)
# Ce script enchaîne automatiquement le contrôle de qualité, le démultiplexage,
# le nettoyage, l'alignement, le post-traitement BAM, l'appel de variants (VCF)
# et l'annotation fonctionnelle optionnelle (SnpEff) dans un seul flux reproductible.
# ==============================================================================

# Mode strict : arrête le script immédiatement en cas d'erreur (-e), de variable
# non définie (-u) ou d'échec dans un pipe (-o pipefail).
# nullglob évite qu'un motif sans correspondance (*.fq / *.fastq) soit traité littéralement.
set -euo pipefail
shopt -s nullglob

# Vérification des 4 arguments obligatoires
if (( $# < 4 )); then
    echo "Usage : $0 <lectures.fq.gz> <reference.fa> <barcodes.txt> <sabre> [adaptateur] [base_snpeff]" >&2
    exit 1
fi

# ------------------------------------------------------------------------------
# Détection automatique du nombre de cœurs CPU (multiplateforme)
# Alloue la moitié des cœurs disponibles (minimum 1) pour accélérer l'analyse
# sans saturer la machine.
# ------------------------------------------------------------------------------
get_cpu_count() {
    if command -v nproc >/dev/null 2>&1; then
        # Linux et Windows (Git Bash / MSYS2 / WSL)
        nproc
    elif command -v sysctl >/dev/null 2>&1; then
        # macOS (et FreeBSD)
        sysctl -n hw.ncpu
    elif [[ -n "${NUMBER_OF_PROCESSORS:-}" ]]; then
        # Fallback natif Windows si nproc est absent
        echo "$NUMBER_OF_PROCESSORS"
    else
        # Valeur par défaut de sécurité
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
# Exemple :
# ./Script/Pipeline.sh input_data/GBS_data/FC20150701_1.fq.gz \
#   input_data/GBS_data/Gmax_275_v2.0.fa input_data/GBS_data/FC20150701_1.txt \
#   sabre AGATCGGAA Glycine_max
# ------------------------------------------------------------------------------
abs_path() {
    echo "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
}

# Convertit les chemins relatifs en chemins absolus pour qu'ils restent valides
# même lorsque le script change de répertoire (ex. étape Sabre).
FASTQ="$(abs_path "$1")"
REF="$(abs_path "$2")"
BARCODES="$(abs_path "$3")"
if [[ -e "$4" ]]; then
    SABRE="$(abs_path "$4")"
else
    SABRE="$4"
fi

# Adaptateur Illumina ($5) et base de données SnpEff optionnelle ($6, vide par défaut)
ADAPTER="${5:-AGATCGGAA}"
SNPEFF_DB="${6:-}"

# ------------------------------------------------------------------------------
# Préparation de l'arborescence à la racine du projet (en dehors de Script/)
# - output/  : fichiers intermédiaires (demux, trimmed, sam, bam, bcf)
# - results/ : résultats finaux importants (rapports QC, VCF, SnpEff, log)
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

# Nettoie les fichiers intermédiaires et anciens rapports QC pour éviter tout mélange entre deux jeux de données
rm -rf "${OUTPUT_DIR}" "${QC_RAW_DIR}" "${QC_TRIM_DIR}"
mkdir -p "${DEMUX_DIR}" "${TRIMMED_DIR}" "${SAM_DIR}" "${BAM_DIR}" "${QC_RAW_DIR}" "${QC_TRIM_DIR}"

# Enregistre automatiquement toute la sortie (stdout + stderr) dans results/pipeline.log
# tout en continuant à l'afficher en temps réel dans le terminal.
exec > >(tee "${LOG_FILE}") 2>&1

echo "=============================================="
echo "Démarrage du pipeline : $(date)"
echo "Nombre de CPU détectés : $NB_CPU"
echo "Nombre de CPU utilisés pour l'analyse : $CPU"
echo "Fichier FASTQ       : $FASTQ"
echo "Génome de référence : $REF"
echo "Codes-barres        : $BARCODES"
echo "Adaptateur          : $ADAPTER"
echo "Base SnpEff         : ${SNPEFF_DB:-Aucune (étape 8 ignorée)}"
echo "Journal (log)       : $LOG_FILE"

# ------------------------------------------------------------------------------
# 1. Contrôle de qualité des lectures brutes (FastQC)
# Rôle : évaluer la qualité Phred des bases, le contenu en GC, la présence
# d'adaptateurs et les séquences surreprésentées avant tout nettoyage.
# ------------------------------------------------------------------------------
echo "=============================================="
echo "1. Contrôle de qualité sur les lectures brutes (FastQC)"
fastqc -t "$CPU" --outdir "${QC_RAW_DIR}" "$FASTQ"

# ------------------------------------------------------------------------------
# 2. Démultiplexage des codes-barres (Sabre)
# Rôle : séparer les lectures regroupées en un fichier par échantillon selon la
# table de codes-barres (-b) et retirer le code-barres en 5'.
# Les lectures non reconnues sont isolées dans output/unknown.fq (-u).
# ------------------------------------------------------------------------------
echo "=============================================="
echo "2. Démultiplexage des codes-barres (Sabre)"
(
    cd "${DEMUX_DIR}"
    "$SABRE" se -f "$FASTQ" -b "$BARCODES" -u "${OUTPUT_DIR}/unknown.fq"
)

# ------------------------------------------------------------------------------
# 3. Coupure des adaptateurs et filtrage qualité/longueur (Cutadapt)
# Rôle : supprimer l'adaptateur en 3' (-a), rogner les bases de qualité Phred
# inférieure à 20 (-q 20) et rejeter les lectures trop courtes < 50 pb (-m 50)
# afin d'améliorer la précision de l'alignement.
# ------------------------------------------------------------------------------
echo "=============================================="
echo "3. Coupure des adaptateurs et filtrage (Cutadapt)"
for file in "${DEMUX_DIR}"/*.{fq,fastq}; do
    sample="$(basename "${file%.*}")"
    cutadapt -j "$CPU" -a "$ADAPTER" -q 20 -m 50 -o "${TRIMMED_DIR}/${sample}.fastq" "$file"
done

# ------------------------------------------------------------------------------
# 4. Contrôle de qualité après découpage (FastQC)
# Rôle : vérifier que les adaptateurs ont bien été retirés et que la qualité
# globale des lectures filtrées est satisfaisante avant l'alignement.
# ------------------------------------------------------------------------------
echo "=============================================="
echo "4. Contrôle de qualité sur les lectures nettoyées (FastQC)"
fastqc -t "$CPU" --outdir "${QC_TRIM_DIR}" "${TRIMMED_DIR}"/*.fastq

# ------------------------------------------------------------------------------
# 5. Indexation du génome de référence et alignement des lectures (BWA)
# Rôle : construire l'index BWA du génome de référence (uniquement si absent)
# puis aligner chaque échantillon sur la référence avec l'algorithme BWA-MEM
# pour générer un fichier d'alignement au format SAM.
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
# Rôle : convertir les fichiers texte SAM en format binaire compressé BAM (-bS),
# trier les alignements par position génomique (requis par BCFtools) et créer
# l'index .bai pour un accès rapide.
# Note GBS : le retrait des duplicats PCR est volontairement omis car les
# lectures issues d'un même site de restriction partagent les mêmes positions.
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
# Rôle : calculer les vraisemblances de génotypes sur l'ensemble des échantillons
# triés (mpileup -Ob -> BCF binaire), puis appeler les SNP et indels avec le
# modèle multi-allélique (-m) en ne gardant que les sites variants (-v) au
# format texte VCF (-Ov).
# ------------------------------------------------------------------------------
echo "=============================================="
echo "7. Appel de variants (BCFtools)"
bcftools mpileup -Ob -f "$REF" -o "${OUTPUT_DIR}/variants.bcf" "${BAM_DIR}"/*.sort.bam
bcftools call -mv -Ov -o "${RESULTS_DIR}/variants.vcf" "${OUTPUT_DIR}/variants.bcf"

# ------------------------------------------------------------------------------
# 8. Annotation fonctionnelle optionnelle des variants (SnpEff - Bonus)
# Rôle : si une base génomique SnpEff est fournie en $6, télécharger la base
# correspondante puis prédire l'impact biologique de chaque variant dans
# variants.ann.vcf, accompagné d'un rapport statistique HTML (snpeff.html).
# ------------------------------------------------------------------------------
echo "=============================================="
if [[ -n "$SNPEFF_DB" ]]; then
    echo "8. Annotation fonctionnelle des variants (SnpEff : ${SNPEFF_DB})"
    snpEff download "$SNPEFF_DB"
    (
        cd "${RESULTS_DIR}"
        snpEff -stats "${RESULTS_DIR}/snpeff.html" "$SNPEFF_DB" "${RESULTS_DIR}/variants.vcf" > "${RESULTS_DIR}/variants.ann.vcf"
    )
else
    echo "8. Annotation SnpEff ignorée (aucune base de données fournie en 6e argument)."
fi

echo "=============================================="
echo "Pipeline terminé avec succès : $(date)"
echo "  Fichiers intermédiaires : ${OUTPUT_DIR}"
echo "  Résultats importants    : ${RESULTS_DIR}"
echo "  Fichier journal (log)   : ${LOG_FILE}"
