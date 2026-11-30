# Pipeline automatisé d'appel de variants

## 1. Objectif et fonctionnement
Ce dépôt contient un pipeline Bash automatisé (`Script/Pipeline.sh`) permettant de réaliser l'appel et l'annotation fonctionnelle de variants (fichier VCF) à partir de lectures brutes FASTQ (*single-end*). Il est conçu pour fonctionner sur n'importe quel jeu de données FASTQ accompagné de son génome de référence et de son fichier de codes-barres, sans paramètre d'espèce codé en dur.

Étapes exécutées dans l'ordre :
1. **QC brut (`FastQC`)** — évalue la qualité des lectures brutes.
2. **Démultiplexage (`Sabre`)** — sépare les échantillons (`.fq` ou `.fastq`) à partir du fichier de codes-barres.
3. **Nettoyage (`Cutadapt`)** — retire l'adaptateur en 3' (`AGATCGGAA` par défaut pour Illumina, modifiable via `$5`), rogne les bases de faible qualité (`-q 20`) et filtre les lectures `< 50 pb` (`-m 50`).
4. **QC post-nettoyage (`FastQC`)** — vérifie la qualité après découpage.
5. **Alignement (`BWA`)** — indexe le génome de référence (si nécessaire) puis aligne les lectures (`bwa mem`).
6. **Post-traitement (`SAMtools`)** — convertit SAM → BAM, trie par coordonnées et indexe.
7. **Appel de variants (`BCFtools`)** — génère les vraisemblances (`mpileup`) et appelle les SNP/indels (`call -mv`) dans `results/variants.vcf`.
8. **Annotation fonctionnelle optionnelle (`SnpEff` — bonus)** — si une base génomique est fournie en `$6`, télécharge la base correspondante et annote `variants.vcf`.

---

## 2. Structure du dépôt
```text
Devoir_2_BVG7003/
├── .gitignore
├── LICENSE
├── README.md
├── WIKI.md                   # Documentation technique détaillée (miroir de l'onglet Wiki)
├── environment.yml
├── Script/
│   └── Pipeline.sh
├── Tools/
│   └── sabre/                # À compiler localement (voir section 4)
├── input_data/
│   └── GBS_data/
│       ├── FC20150701_1.fq.gz
│       ├── FC20150701_1.txt
│       └── Gmax_275_v2.0.fa  # À télécharger localement (non suivi par Git, > 100 Mo)
├── output/                   # Généré à l'exécution (fichiers intermédiaires ignorés par Git)
│   ├── demux/
│   ├── trimmed/
│   ├── sam/
│   ├── bam/
│   ├── unknown.fq
│   └── variants.bcf
└── results/                  # Résultats finaux (exemples de sortie inclus sur GitHub)
    ├── fastqc_raw/
    ├── fastqc_trimmed/
    ├── pipeline.log
    ├── variants.vcf
    ├── variants.ann.vcf
    ├── snpeff.html
    └── snpeff.genes.txt
```

---

## 3. Entrées et sorties

### Entrées requises
- **Lectures brutes (`.fq.gz` / `.fastq.gz`)** : fichier FASTQ *single-end*.
- **Génome de référence (`.fa` / `.fasta`)** : séquence FASTA de référence.
- **Codes-barres (`.txt`)** : fichier délimité par tabulation ou espace au format `sabre se` (`<barcode> <fichier.fq>`).

### Sorties générées
| Dossier | Fichiers | Outil | Contenu |
|---|---|---|---|
| `results/` | `fastqc_raw/*`, `fastqc_trimmed/*` | FastQC | Rapports de qualité (`.html`, `.zip`) avant et après nettoyage |
| `results/` | `variants.vcf` | BCFtools | Variants appelés (SNP et indels) |
| `results/` | `variants.ann.vcf`, `snpeff.html`, `snpeff.genes.txt` | SnpEff | Variants annotés, rapport HTML et tableau par gène *(générés si `$6` est fourni)* |
| `results/` | `pipeline.log` | Pipeline | Journal complet de l'exécution (`stdout` + `stderr`) |
| `output/` | `demux/*.fq` (ou `.fastq`), `unknown.fq` | Sabre | Lectures démultiplexées et lectures non reconnues |
| `output/` | `trimmed/*.fastq` | Cutadapt | Lectures nettoyées |
| `output/` | `sam/*.sam` | BWA | Alignements bruts |
| `output/` | `bam/*.bam`, `*.sort.bam`, `*.bai` | SAMtools | Alignements binaires, triés et indexés |
| `output/` | `variants.bcf` | BCFtools | Fichier BCF intermédiaire (`mpileup`) |

---

## 4. Dépendances et installation

Tous les outils (`fastqc`, `cutadapt`, `bwa`, `samtools`, `bcftools`, `snpeff`) sont regroupés dans un seul environnement Conda nommé **`devoir_2`** (`sabre` est compilé séparément).

1. **Cloner le dépôt :**
   ```bash
   git clone [https://github.com/OliV-cell/Devoir_2_BVG7003.git](https://github.com/OliV-cell/Devoir_2_BVG7003.git)
   cd Devoir_2_BVG7003
   ```

2. **Créer et activer l'environnement Conda `devoir_2` :**
   ```bash
   conda env create -f environment.yml
   conda activate devoir_2
   ```
   *En cas de problème avec `environment.yml`, utilisez la commande manuelle :*
   ```bash
   conda create -n devoir_2 -c conda-forge -c bioconda fastqc cutadapt bwa samtools bcftools snpeff
   conda activate devoir_2
   ```

3. **Installer Sabre manuellement** *(non disponible sur Bioconda pour `osx-arm64` — voir [Sabre](https://github.com/najoshi/sabre))* :
   ```bash
   mkdir -p Tools && cd Tools
   git clone [https://github.com/najoshi/sabre.git](https://github.com/najoshi/sabre.git)
   cd sabre && make
   cp sabre "$CONDA_PREFIX/bin/"
   cd ../..
   sabre --help
   ```

4. **Télécharger le génome de référence (jeu de données test — *Glycine max*) :**

   > [!IMPORTANT]
   > Le génome de référence (`.fa`, ~1 Go) n'est pas inclus sur GitHub (limite de 100 Mo). Placez le fichier `Gmax_275_v2.0.fa` du cours (ou téléchargez la référence de votre choix, décompressée avec `gunzip`) dans `input_data/GBS_data/`.
   >
   > **Cohérence des noms de chromosomes pour SnpEff :** la version Phytozome (`Gmax_275_v2.0.fa`) nomme les chromosomes `Chr01`–`Chr20`, tandis qu'Ensembl Plants (`Glycine_max_v2.1`) utilise `1`–`20`. Assurez-vous que les noms de contigs de votre FASTA correspondent à la base SnpEff choisie.

5. **Rendre le script exécutable :**
   ```bash
   chmod +x Script/Pipeline.sh
   ```

---

## 5. Exécution du pipeline

Activez d'abord votre environnement Conda (`conda activate devoir_2`), puis lancez le script depuis la racine du dépôt (chemins relatifs supportés ; CPU alloués automatiquement à `NB_CPU / 2`) :

```bash
./Script/Pipeline.sh <lectures.fq.gz> <reference.fa> <barcodes.txt> <sabre> [adaptateur] [base_snpeff]
```

| Arg. | Variable | Description | Défaut |
|---|---|---|---|
| `$1` | `FASTQ` | Lectures brutes (`.fq.gz` / `.fastq.gz`) | *(obligatoire)* |
| `$2` | `REF` | Génome de référence (`.fa` / `.fasta`) | *(obligatoire)* |
| `$3` | `BARCODES` | Fichier de codes-barres (`.txt`) | *(obligatoire)* |
| `$4` | `SABRE` | `sabre` (si copié dans `$CONDA_PREFIX/bin/`) ou chemin relatif (ex. `Tools/sabre/sabre`) | *(obligatoire)* |
| `$5` | `ADAPTER` | Séquence de l'adaptateur en 3' (Illumina par défaut, modifiable) | `AGATCGGAA` |
| `$6` | `SNPEFF_DB` | Base génomique SnpEff (optionnelle ; l'étape 8 est ignorée si vide) | *(vide)* |

### Exemple (jeu de données du soja avec annotation SnpEff)
```bash
./Script/Pipeline.sh input_data/GBS_data/FC20150701_1.fq.gz input_data/GBS_data/Gmax_275_v2.0.fa input_data/GBS_data/FC20150701_1.txt sabre AGATCGGAA Glycine_max
```
*(Pour exécuter sans annotation SnpEff sur un autre jeu de données, omettez simplement `$6`. Si vous n'avez pas copié `sabre` dans `$CONDA_PREFIX/bin/`, passez `Tools/sabre/sabre` en `$4`.)*

---

### Compréhension des résultats
- **`results/fastqc_raw/` et `results/fastqc_trimmed/` :** ouvrez les fichiers `*_fastqc.html` dans un navigateur pour comparer la qualité des bases et confirmer le retrait des adaptateurs après `Cutadapt`.
- **`results/variants.vcf` :** fichier tabulé standard contenant chaque variant détecté (`CHROM`, `POS`, `REF`, `ALT`, `QUAL`, `INFO`, et les génotypes par échantillon). Pour compter les variants : `grep -v '^#' results/variants.vcf | wc -l`.
- **`results/variants.ann.vcf`, `results/snpeff.html` et `results/snpeff.genes.txt` :** enrichissent chaque variant avec le champ `ANN=` (gène touché, type d'effet et impact : `HIGH`, `MODERATE`, `LOW`, `MODIFIER`) et résument les statistiques dans le rapport HTML et le tableau TSV par gène. Pour vérifier que l'annotation a bien été appliquée : `grep -m 5 'ANN=' results/variants.ann.vcf`.

---

## 6. Fichier journal (logs) et dépannage

### Fichier journal automatique
Le script utilise `set -euo pipefail` (arrêt immédiat en cas d'erreur) et enregistre automatiquement l'intégralité de son exécution dans **`results/pipeline.log`** (via `tee`), incluant les paramètres utilisés, l'horodatage et tous les messages d'erreur ou d'avertissement des outils.

### Dépannage rapide
- **Outil introuvable (`command not found`) :** vérifiez que l'environnement Conda est activé (`conda activate devoir_2`).
- **Sabre introuvable :** compilez `sabre` dans `Tools/sabre` (section 4.3) et passez `sabre` (si copié dans `$CONDA_PREFIX/bin/`) ou `Tools/sabre/sabre` en `$4`.
- **SnpEff introuvable :** le script détecte automatiquement `snpEff` et `snpeff` ; vérifiez toutefois que le paquet est installé dans l'environnement actif (`which snpEff snpeff`).
- **0 variant annoté dans `variants.ann.vcf` (`ERROR_CHROMOSOME_NOT_FOUND`) :** les noms de chromosomes du génome de référence (ex. `Chr01` vs `1`) ne correspondent pas à la base SnpEff choisie.
- **VCF vide :** vérifiez le taux d'alignement avec `samtools flagstat output/bam/<echantillon>.sort.bam`.

Pour le détail complet de chaque étape, les avertissements attendus et les solutions de dépannage, consultez [WIKI.md](WIKI.md) ou l'[onglet Wiki du dépôt](https://github.com/OliV-cell/Devoir_2_BVG7003/wiki).
