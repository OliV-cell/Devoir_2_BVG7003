# Pipeline automatisé d'appel de variants

## 1. Objectif et fonctionnement
Ce dépôt contient un pipeline Bash automatisé (`Script/Pipeline.sh`) permettant de réaliser l'appel et l'annotation fonctionnelle de variants (fichier VCF) à partir de lectures brutes FASTQ (*single-end*). Il fonctionne sur n'importe quel jeu de données FASTQ accompagné de son génome de référence. Ici, il est configuré par défaut pour le **soja (*Glycine max*)** et des lectures **Illumina**.

Étapes exécutées dans l'ordre :
1. **QC brut (`FastQC`)** — évalue la qualité des lectures brutes.
2. **Démultiplexage (`Sabre`)** — sépare les échantillons (`.fq`) à partir du fichier de codes-barres.
3. **Nettoyage (`Cutadapt`)** — retire l'adaptateur **Illumina** (`AGATCGGAA` par défaut, modifiable via `$5`), rogne les bases faibles (`-q 20`) et filtre les lectures `< 50 pb` (`-m 50`).
4. **QC post-nettoyage (`FastQC`)** — vérifie la qualité après découpage.
5. **Alignement (`BWA`)** — indexe le génome de référence (si nécessaire) puis aligne les lectures (`bwa mem`).
6. **Post-traitement (`SAMtools`)** — convertit SAM → BAM, trie par coordonnées et indexe.
7. **Appel de variants (`BCFtools`)** — génère les vraisemblances (`mpileup`) et appelle les SNP/indels (`call -mv`) dans `variants.vcf`.
8. **Annotation (`SnpEff`)** — télécharge la base génomique (`Glycine_max` par défaut, modifiable via `$6`) et annote `variants.vcf`.

> **Note sur les duplicats PCR :** le retrait des doublons est volontairement omis car les données sont de type **GBS** (*Genotyping-by-Sequencing*), où les lectures issues d'un même site de restriction partagent naturellement les mêmes coordonnées de départ.

---

## 2. Structure du dépôt final
```text
Devoir_2_BVG7003/
├── .gitignore
├── LICENSE
├── README.md
├── environment.yml
├── Script/
│   └── Pipeline.sh
├── Tools/
│   └── sabre/
├── input_data/
│   └── GBS_data/
│       ├── FC20150701_1.fq.gz
│       ├── FC20150701_1.txt
│       └── Gmax_275_v2.0.fa
├── output/
│   ├── demux/
│   ├── trimmed/
│   ├── sam/
│   ├── bam/
│   ├── unknown.fq
│   └── variants.bcf
└── results/
    ├── fastqc_raw/
    ├── fastqc_trimmed/
    ├── pipeline.log
    ├── variants.vcf
    ├── variants.ann.vcf
    └── snpeff.html
```

---

## 3. Entrées et sorties

### Entrées requises
- **Lectures brutes (`.fq.gz` / `.fastq.gz`)** : fichier FASTQ *single-end*.
- **Génome de référence (`.fa` / `.fasta`)** : séquence FASTA de référence.
- **Codes-barres (`.txt`)** : fichier tabulé au format `sabre se` (`<barcode> <fichier.fq>`).

### Sorties générées
| Dossier | Fichiers | Outil | Contenu |
|---|---|---|---|
| `results/` | `fastqc_raw/*`, `fastqc_trimmed/*` | FastQC | Rapports de qualité (`.html`, `.zip`) avant et après nettoyage |
| `results/` | `variants.vcf` | BCFtools | Variants appelés (SNP et indels) |
| `results/` | `variants.ann.vcf`, `snpeff.html` | SnpEff | Variants annotés et rapport HTML |
| `results/` | `pipeline.log` | Pipeline | Journal complet de l'exécution (`stdout` + `stderr`) |
| `output/` | `demux/*.fq`, `unknown.fq` | Sabre | Lectures démultiplexées et non reconnues |
| `output/` | `trimmed/*.fastq` | Cutadapt | Lectures nettoyées |
| `output/` | `sam/*.sam` | BWA | Alignements bruts |
| `output/` | `bam/*.bam`, `*.sort.bam`, `*.bai` | SAMtools | Alignements binaires, triés et indexés |
| `output/` | `variants.bcf` | BCFtools | Fichier BCF intermédiaire (`mpileup`) |

---

## 4. Dépendances et installation

Tous les outils (`fastqc`, `sabre`, `cutadapt`, `bwa`, `samtools`, `bcftools`, `snpeff`) sont regroupés dans un seul environnement Conda nommé **`devoir_2`**.

1. **Cloner le dépôt :**
   ```bash
   git clone https://github.com/OliV-cell/Devoir_2_BVG7003.git
   cd Devoir_2_BVG7003
   ```

2. **Créer et activer l'environnement Conda `devoir_2` :**
   ```bash
   conda env create -f environment.yml
   conda activate devoir_2
   ```
   *S'il y a un problème, lancez la commande manuelle :*
   ```bash
   conda create -n devoir_2 -c conda-forge -c bioconda fastqc cutadapt bwa samtools bcftools snpeff parallel
   conda activate devoir_2
   ```


3. **Installer Sabre manuellement** *(non disponible sur Bioconda pour `osx-arm64` — voir [Sabre](https://github.com/najoshi/sabre))* :
   ```bash
   cd Tools
   git clone https://github.com/najoshi/sabre.git
   cd sabre && make
   cp sabre "$CONDA_PREFIX/bin/"
   sabre --help
   ```

4. **Télécharger le génome de référence (*Glycine max*) :**

   > [!IMPORTANT]
   > Le génome de référence (`.fa`, ~1 Go) n'est pas inclus sur GitHub (limite de 100 Mo). Téléchargez-le avant de lancer le pipeline (sur [Ensembl Plants](https://plants.ensembl.org/Glycine_max/Info/Index) ou via `Gmax_275_v2.0.fa` du cours), décompressez-le (`gunzip`), puis placez-le dans `input_data/GBS_data/`.

5. **Rendre le script exécutable :**
   ```bash
   chmod +x Script/Pipeline.sh
   ```

---

## 5. Exécution du pipeline

Lancez le script depuis la racine du dépôt (chemins relatifs supportés ; CPU alloués automatiquement à `NB_CPU / 2`) :

```bash
./Script/Pipeline.sh <lectures.fq.gz> <reference.fa> <barcodes.txt> <sabre> [adaptateur] [base_snpeff]
```

| Arg. | Variable | Description | Défaut |
|---|---|---|---|
| `$1` | `FASTQ` | Lectures brutes (`.fq.gz` / `.fastq.gz`) | *(obligatoire)* |
| `$2` | `REF` | Génome de référence (`.fa` / `.fasta`) | *(obligatoire)* |
| `$3` | `BARCODES` | Fichier de codes-barres (`.txt`) | *(obligatoire)* |
| `$4` | `SABRE` | Chemin vers `sabre` (ou `sabre` si dans le `$PATH`) | *(obligatoire)* |
| `$5` | `ADAPTER` | Adaptateur à couper (**Illumina** ici, modifiable au besoin) | `AGATCGGAA` |
| `$6` | `SNPEFF_DB` | Base génomique SnpEff (modifiable selon l'organisme) | `Glycine_max` |

### Exemple (jeu de données du soja)
```bash
./Script/Pipeline.sh input_data/GBS_data/FC20150701_1.fq.gz input_data/GBS_data/Gmax_275_v2.0.fa input_data/GBS_data/FC20150701_1.txt Tools/sabre/sabre AGATCGGAA Glycine_max
```
*(Les arguments `$5` et `$6` sont optionnels. Pour un autre organisme ou kit, remplacez simplement les arguments directement dans la commande.)*

---

### Compréhension des résultats
- **`results/fastqc_raw/` et `fastqc_trimmed/` :** ouvrir les fichiers `*_fastqc.html` dans un navigateur pour comparer la qualité des bases et confirmer le retrait des adaptateurs après `Cutadapt`.
- **`results/variants.vcf` :** fichier tabulé standard contenant chaque variant détecté (`CHROM`, `POS`, `REF`, `ALT`, `QUAL`, `INFO`, et les génotypes par échantillon). Pour compter les variants : `grep -v '^#' results/variants.vcf | wc -l`.
- **`results/variants.ann.vcf` et `results/snpeff.html` :** enrichit chaque variant avec le champ `ANN=` (gène touché, type d'effet et niveau d'impact : `HIGH`, `MODERATE`, `LOW`, `MODIFIER`) et résume les statistiques globales dans le rapport HTML.

---

## 6. Fichier journal (logs) et dépannage

### Fichier journal automatique
Le script utilise `set -euo pipefail` (arrêt immédiat en cas d'erreur) et enregistre automatiquement l'intégralité de son exécution dans **`results/pipeline.log`** (via `tee`), incluant les paramètres utilisés, l'horodatage et tous les messages d'erreur ou d'avertissement des outils.

### Dépannage rapide
- **Environnement Conda introuvable :** vérifiez que `devoir_2` existe (`conda env list`).
- **Sabre introuvable :** compilez `sabre` dans `Tools/sabre` (étape 3) et passez `Tools/sabre/sabre` en `$4`.
- **SnpEff introuvable :** selon la version Conda, la commande peut être `snpeff` en minuscules (`which snpEff snpeff`).
- **VCF vide :** vérifiez l'alignement avec `samtools flagstat output/bam/<echantillon>.sort.bam`.

Pour le détail complet de chaque étape, les avertissements attendus et le dépannage, consultez le [Wiki du dépôt](https://github.com/OliV-cell/Devoir_2_BVG7003/wiki).
