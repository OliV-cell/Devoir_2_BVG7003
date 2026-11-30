# Wiki du pipeline — Guide technique étape par étape et dépannage

Référence technique détaillée pour le script [`Script/Pipeline.sh`](https://github.com/OliV-cell/Devoir_2_BVG7003/blob/main/Script/Pipeline.sh).

---

## Vue d'ensemble du flux de travail

```text
FASTQ ($1) + REF ($2) + BARCODES ($3) + SABRE ($4) [+ ADAPTER ($5)] [+ SNPEFF_DB ($6)]
 ├─► [1] FastQC (brut)             ─► results/fastqc_raw/
 ├─► [2] Sabre                     ─► output/demux/*.fq (ou *.fastq) + output/unknown.fq
 ├─► [3] Cutadapt (-a -q 20 -m 50) ─► output/trimmed/*.fastq
 ├─► [4] FastQC (nettoyé)          ─► results/fastqc_trimmed/
 ├─► [5] BWA index + BWA-MEM       ─► output/sam/*.sam
 ├─► [6] SAMtools view/sort/index  ─► output/bam/*.bam, *.sort.bam, *.sort.bam.bai
 ├─► [7] BCFtools mpileup + call   ─► output/variants.bcf -> results/variants.vcf
 └─► [8] SnpEff (si $6 fourni)     ─► results/variants.ann.vcf + results/snpeff.html + results/snpeff.genes.txt
```

---

## Référence détaillée par étape

### Initialisation et gestion des ressources
- **Action :** Active le mode strict (`set -euo pipefail`) et `shopt -s nullglob`, vérifie la présence des 4 arguments obligatoires, détecte le nombre de cœurs CPU (`nproc` / `sysctl -n hw.ncpu`), alloue `NB_CPU / 2` (minimum `1`) et convertit les chemins relatifs d'entrée en chemins absolus pour sécuriser les changements de répertoire. Redirige toute la sortie vers `results/pipeline.log` via `tee`.
- **Prérequis :** L'environnement Conda (`conda activate devoir_2`) doit être activé avant de lancer le script afin de garantir la compatibilité avec n'importe quel nom d'environnement et d'éviter les conflits entre `set -u` et `conda activate`.
- **Erreurs fréquentes :**
  - Arguments manquants → Le script affiche l'aide (`Usage`) et s'arrête. Vérifiez que les 4 arguments obligatoires (`FASTQ`, `REF`, `BARCODES`, `SABRE`) sont bien fournis.
  - `command not found` → Vérifiez que l'environnement Conda contenant les outils bioinformatiques est bien actif (`conda info --envs`).

### 1. Contrôle de qualité des lectures brutes (`FastQC`)
- **Commande :** `fastqc -t "$CPU" --outdir "${QC_RAW_DIR}" "$FASTQ"`
- **Rôle :** Évalue la qualité Phred par position, la distribution en GC, la présence d'adaptateurs et les séquences surreprésentées avant le prétraitement.
- **Avertissements attendus :** Un biais de composition des bases en 5' (dû aux codes-barres et au site de restriction GBS) ainsi qu'une détection d'adaptateurs en 3' sont normaux à cette étape.

### 2. Démultiplexage des codes-barres (`Sabre`)
- **Commande :** `"$SABRE" se -f "$FASTQ" -b "$BARCODES" -u "${OUTPUT_DIR}/unknown.fq"` (exécutée dans `output/demux/`)
- **Rôle :** Sépare les lectures multiplexées en un fichier par échantillon selon la table de codes-barres et retire le code-barres en 5'. Les lectures sans correspondance sont placées dans `output/unknown.fq`.
- **Erreurs fréquentes :**
  - Fichiers de sortie vides ou taux élevé dans `unknown.fq` → Vérifiez que le fichier de codes-barres respecte le format `<barcode> <nom_fichier.fq>` avec des fins de ligne Unix (`LF` et non Windows `CRLF` ; corrigible avec `sed -i 's/\r$//' <barcodes.txt>`).
  - `Permission denied` ou introuvable sur `$4` → Vérifiez que `sabre` est compilé (`make`) et exécutable.

### 3. Coupure des adaptateurs et filtrage (`Cutadapt`)
- **Commande :** `cutadapt -j "$CPU" -a "$ADAPTER" -q 20 -m 50 -o "${TRIMMED_DIR}/${sample}.fastq" "$file"`
- **Justification des seuils :**
  - `-a "$ADAPTER"` (`AGATCGGAA` par défaut) : retire les séquences d'adaptateurs Illumina résiduelles en 3'.
  - `-q 20` : rogne les bases en extrémité dont le score Phred est inférieur à 20 (probabilité d'erreur > 1 %).
  - `-m 50` : rejette les lectures de moins de 50 pb après découpage pour éviter les alignements ambigus.
- **Erreurs fréquentes :**
  - Aucun fichier traité → Assurez-vous que les fichiers produits par Sabre dans `output/demux/` portent l'extension `.fq` ou `.fastq`.

### 4. Contrôle de qualité après nettoyage (`FastQC`)
- **Commande :** `fastqc -t "$CPU" --outdir "${QC_TRIM_DIR}" "${TRIMMED_DIR}"/*.fastq`
- **Rôle :** Confirme la disparition des adaptateurs en 3' et l'amélioration globale des scores de qualité avant l'alignement.

### 5. Indexation du génome de référence et alignement (`BWA-MEM`)
- **Commandes :** `bwa index "$REF"` (exécutée uniquement si `${REF}.bwt` n'existe pas), puis `bwa mem -t "$CPU" "$REF" "$file" > "${SAM_DIR}/${sample}.sam"`.
- **Rôle :** Indexe la référence une seule fois puis aligne les lectures filtrées de chaque échantillon avec `BWA-MEM`.
- **Erreurs fréquentes :**
  - `Permission denied` lors de `bwa index` → Le dossier contenant `$REF` doit être accessible en écriture.
  - Indexation lente : normale lors de la première exécution sur un génome de ~1 Go (environ 10–15 minutes) ; les exécutions suivantes réutilisent automatiquement les fichiers d'index existants.

### 6. Conversion SAM → BAM, tri et indexation (`SAMtools`)
- **Commandes :** `samtools view -@ "$CPU" -bS` → `samtools sort -@ "$CPU"` → `samtools index`.
- **Rôle :** Compresse les alignements au format binaire BAM, les trie par coordonnées génomiques (prérequis de `BCFtools`) et crée les index `.bai`.
- **Note méthodologique (duplicats PCR) :** La suppression des doublons (`samtools markdup`) est volontairement omise pour les données GBS, car les fragments générés par enzyme de restriction commencent naturellement aux mêmes positions génomiques.

### 7. Appel de variants (`BCFtools`)
- **Commandes :** `bcftools mpileup -Ob -f "$REF" -o "${OUTPUT_DIR}/variants.bcf" "${BAM_DIR}"/*.sort.bam` → `bcftools call -mv -Ov -o "${RESULTS_DIR}/variants.vcf" "${OUTPUT_DIR}/variants.bcf"`.
- **Rôle :** Calcule les vraisemblances de génotypes sur tous les échantillons triés (`mpileup`, format BCF compressé `-Ob`), puis appelle les SNP et indels selon le modèle multi-allélique (`-m`) en conservant uniquement les sites variants (`-v`) dans un VCF texte (`-Ov`).
- **Avertissements / Erreurs fréquentes :**
  - `variants.vcf` vide (seulement l'en-tête `#`) → Vérifiez que les lectures s'alignent bien sur la référence avec `samtools flagstat output/bam/*.sort.bam` et vérifiez la correspondance entre le jeu de données et le génome de référence.

### 8. Annotation fonctionnelle des variants (`SnpEff` — Bonus)
- **Condition d'exécution :** Exécutée uniquement si un 6e argument (`SNPEFF_DB`) est fourni.
- **Commandes :** `snpEff download "$SNPEFF_DB"` → `snpEff -stats "${RESULTS_DIR}/snpeff.html" "$SNPEFF_DB" "${RESULTS_DIR}/variants.vcf" > "${RESULTS_DIR}/variants.ann.vcf"` (le script détecte automatiquement `snpEff` ou `snpeff`).
- **Rôle :** Télécharge la base de données génomique demandée, prédit l'effet biologique de chaque variant (synonyme, faux-sens, intergénique, décalage du cadre de lecture, etc.) dans `variants.ann.vcf` et génère un résumé statistique dans `snpeff.html` ainsi que le tableau par gène `snpeff.genes.txt`.
- **Avertissements / Erreurs fréquentes :**
  - `snpEff: command not found` → Vérifiez que le paquet `snpeff` est bien installé dans l'environnement Conda actif (`which snpEff snpeff`).
  - `ERROR_CHROMOSOME_NOT_FOUND` ou 0 variant annoté → Les noms de chromosomes dans `variants.vcf` (issus de `$REF`, ex. `Chr01`) ne correspondent pas à ceux de la base SnpEff (ex. `1` sur Ensembl Plants). Utilisez une base SnpEff et un FASTA partageant la même convention de nommage.
  - `java.lang.OutOfMemoryError` → Augmentez la mémoire allouée à Java avant de relancer le script : `export _JAVA_OPTIONS="-Xmx4g"`.
