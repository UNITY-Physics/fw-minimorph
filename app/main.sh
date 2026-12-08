#!/bin/bash
set -euo pipefail
set -x

# Module: Pipeline for segmenting infant brain images on Flywheel
# Author: Chiara Casella, Niall Bourke


# Overview:
# This script is designed to segment infant brain images on Flywheel. The pipeline consists of the following steps:
# 1. Register the input image to an age-specific template image
# 2. Apply the resulting transformations to predefined segmentation priors and segmentation masks (template space), to bring them into the subject's native space
# 3. Segment the input image in native space using ANTs Atropos, with three priors (tissue, CSF, skull)
# 4. Refine the resulting segmentation posteriors to separate the ventricles from the remaining CSF, and the subcortical grey matter areas from the rest of the tissue
# 5. Extract volume estimates from the segmentations

#This pipeline should be used with the output of mrr-axireg.

#The Final_segmentation_atlas.nii.gz includes the following labels: supratentorial tissue, supratentorial csf, ventricles, cerebellum, cerebellum csf, brainstem, brainstem_csf, left_thalamus, 
#left_caudate, left_putamen,	left_globus_pallidus,	right_thalamus,	right_caudate,	right_putamen, right_globus_pallidus

#The Final_segmentation_atlas_with_callosum.nii.gz includes all the labels above, as well as the following callosal parcellations: posterior, mid-posterior, central, mid-anterior, anterior

#Brainstem and brainstem CSF labels were additionally created as exclusion regions because coverage of the inferior field of view was inconsistent across scans. 
#Excluding these regions reduces the risk of introducing segmentation artefacts or bias related to variable brainstem coverage rather than true anatomical differences.

# Usage:
# This script is designed to be run as a Flywheel Gear. The script takes two inputs:
# 1. The input image to segment
# 2. The age of the template to use in months (e.g. 3, 6, 12, 24, 48, 72)

# The script assumes that the input image is in NIfTI format. The script outputs the segmentations in native space.


# NOTES:
# Need txt output of volumes - I have added commands to extract volumes
# clean up intermediate files - I have saved final files to $OUTPUT_DIR, and intermediate files to $WORK_DIR
# slicer bet & segmentations in native space (-A) - added these too


# Initialise the FSL environment
. ${FSLDIR}/etc/fslconf/fsl.sh

#Define inputs
input_file=$1
age=$2

# Define the paths
FLYWHEEL_BASE=/flywheel/v0
INPUT_DIR=$FLYWHEEL_BASE/input/
WORK_DIR=$FLYWHEEL_BASE/work
OUTPUT_DIR=$FLYWHEEL_BASE/output
TEMPLATE_DIR=$FLYWHEEL_BASE/app/templates/${age}/
CONTAINER='[flywheel/ants-segmentation]'
template=${TEMPLATE_DIR}/template_${age}_degibbs_padded.nii.gz
template_mask=${TEMPLATE_DIR}/brainMask.nii.gz

echo "permissions"
ls -ltra /flywheel/v0/

##############################################################################
# Handle INPUT file
# Check that input file exists

if [[ -e $input_file ]]; then
  echo "${CONTAINER}  Input file found: ${input_file}"

    # Determine the type of the input file
  if [[ "$input_file" == *.nii ]]; then
    type=".nii"
  elif [[ "$input_file" == *.nii.gz ]]; then
    type=".nii.gz"
  fi
  # Get the base filename
  # base_filename=`basename "$input_file" $type`
  native_img=`basename $input_file`
  native_img="${native_img%.nii.gz}"

else
  echo "${CONTAINER} no inputs were found within input directory $INPUT_DIR"
  exit 1
fi

# ##############################################################################

echo -e "\n --- Step 1: Register image to template --- "

# Define outputs in the following steps
native_bet_image=${WORK_DIR}/native_bet_image.nii.gz
native_brain_mask=${WORK_DIR}/native_brain_mask.nii.gz
input_file_DN=${WORK_DIR}/DN.nii.gz
input_file_BC=${WORK_DIR}/DN_BC.nii.gz

#bet image to help with registration to template
DenoiseImage -i ${input_file} -o ${input_file_DN}
N4BiasFieldCorrection -i ${input_file_DN} -o ${input_file_BC}
mri_synthstrip -i ${input_file_BC} -o ${native_bet_image} -m ${native_brain_mask} -b 2
sync
echo "BET image and mask created"
ls ${native_bet_image} ${native_brain_mask}
echo "***"  

sleep 3

# Register native BET image to template brain
echo "Registering native BET image to template brain"
#export ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS=4
export ANTS_RANDOM_SEED=1234

# Rigid + Affine registration with the validated ULF settings
antsRegistration -d 3 --float 1 \
  --random-seed 1234 \
  --output "[${WORK_DIR}/affine_,${WORK_DIR}/affine_Warped.nii.gz]" \
  --use-histogram-matching 0 \
  --winsorize-image-intensities '[0.005,0.995]' \
  --initial-moving-transform "[${template},${native_bet_image},1]" \
  --interpolation Linear \
  --transform 'Rigid[0.1]' \
    --metric "MI[${template},${native_bet_image},1,48,Regular,0.5]" \
    --convergence '[1200x1000x500x250,1e-6,10]' \
    --shrink-factors 8x4x2x1 \
    --smoothing-sigmas 3x2x1x0mm \
  --transform 'Affine[0.05]' \
    --metric "MI[${template},${native_bet_image},1,48,Regular,0.5]" \
    --convergence '[1000x1000x500x250,1e-6,10]' \
    --shrink-factors 8x4x2x1 \
    --smoothing-sigmas 3x2x1x0mm \
  --write-composite-transform 0

# SyN starts automatically using the estimated affine transform
antsRegistration -d 3 --float 1 \
  --random-seed 1234 \
  --output "[${WORK_DIR}/syn_,${WORK_DIR}/syn_Warped.nii.gz]" \
  --use-histogram-matching 0 \
  --winsorize-image-intensities '[0.005,0.995]' \
  --initial-moving-transform "${WORK_DIR}/affine_0GenericAffine.mat" \
  --interpolation Linear \
  --transform 'SyN[0.1,3,0]' \
    --metric "CC[${template},${native_bet_image},1,4]" \
    --convergence '[100x70x50x20,1e-6,10]' \
    --shrink-factors 6x4x2x1 \
    --smoothing-sigmas 3x2x1x0mm \
  --masks "[${template_mask},${native_brain_mask}]" \
  --write-composite-transform 1

# Ensure outputs were generated before transforming spatial priors
for required in "${WORK_DIR}/affine_0GenericAffine.mat" \
                "${WORK_DIR}/syn_Composite.h5" \
                "${WORK_DIR}/syn_InverseComposite.h5"; do
  test -s "$required"
done

# Save registration outputs to a zip in the output dir (downstream steps read them from WORK_DIR)
rm -f "${OUTPUT_DIR}/registration_outputs.zip"
zip -j "${OUTPUT_DIR}/registration_outputs.zip" \
   "${WORK_DIR}/affine_Warped.nii.gz" "${WORK_DIR}/syn_Warped.nii.gz" \
   "${WORK_DIR}/affine_0GenericAffine.mat" "${WORK_DIR}/syn_Composite.h5" \
   "${WORK_DIR}/syn_InverseComposite.h5"

sync
sleep 3
echo "antsRegistrationSyN done"
echo "***"

echo -e "\n --- Step 2: Apply registration to segmentation priors --- "
# Inverse composite contains affine and SyN transforms
INVERSE_WARP="${WORK_DIR}/syn_InverseComposite.h5"

# Transform priors (template space) to each subject's native space
echo "Transforming priors to native space for segmentation"
items=(
    "${TEMPLATE_DIR}/prior1_scale.nii.gz"
    "${TEMPLATE_DIR}/prior2_scale.nii.gz"
    "${TEMPLATE_DIR}/prior3_scale.nii.gz"
)

for item in "${items[@]}"; do
item_name=$(basename "$item" .nii.gz)
output_prior="${item_name}.nii.gz"
echo "*** Transforming ${item} ***"
echo "*** Output: ${WORK_DIR}/"${output_prior}" ***"
antsApplyTransforms -d 3 -i "${item}" -r ${native_bet_image} -o ${WORK_DIR}/"${output_prior}" -t "${INVERSE_WARP}" 
sync
echo "$item_name transformed and saved to ${output_prior}"
done

# Transform ventricles and subcortical grey matter masks (template space) to each subject's native space
echo "Transforming masks to native space"
items=(
    "${TEMPLATE_DIR}/ventricles_mask_0p55mm.nii.gz"
    "${TEMPLATE_DIR}/BCP_mask_padded_0p55mm.nii.gz"
    "${TEMPLATE_DIR}/cerebellum_mask_dilate_clean_padded_0p55mm.nii.gz"
    "${TEMPLATE_DIR}/callosum_mask_relabelled_padded_0p55mm.nii.gz"
    "${TEMPLATE_DIR}/brainstem_mask_dilate_clean_padded_0p55mm.nii.gz"
)

for item in "${items[@]}"; do
  item_name=$(basename "$item" .nii.gz)
  output_mask="${item_name}.nii.gz"
  if antsApplyTransforms -d 3 -i "${item}" -r ${native_bet_image} -o ${WORK_DIR}/"${output_mask}" -n NearestNeighbor -t "${INVERSE_WARP}"; then
    echo "*** Transforming ${item} ***"
    echo "*** Output: ${WORK_DIR}/"${output_mask}" ***"
  else
    echo "Error: Failed to transform ${item}"
    exit 1
  fi
  sync
done

# Run Atropos
#echo -e "\n --- Step 3: Segmenting images --- "
#fslmaths ${native_brain_mask} -dilM -dilM ${WORK_DIR}/native_brain_mask_dil.nii.gz
#sync
#antsAtroposN4.sh -d 3 \
#  -a "${input_file_DN}" \
#  -x "${WORK_DIR}/native_brain_mask_dil.nii.gz" \
#  -p "${WORK_DIR}/prior%d_scale.nii.gz" \
#  -c 3 -y 1 -y 2 \
#  -w 0.3 \
#  -r '[0.4,1x1x1]' \
#  -g 0 -u 0 \
#  -o "${WORK_DIR}/ants_atropos_"
#sync
#echo -e "\n Past Atropos segmentation step "

#sleep 3

# Run Atropos
echo -e "\n --- Step 3: Segmenting images --- "
fslmaths ${native_brain_mask} -dilM -dilM ${WORK_DIR}/native_brain_mask_dil.nii.gz
sync

# Conditional cropping for large image matrices
CROP_THRESHOLD=10000000
CROP_MARGIN_MM=5
CROP_ENABLED=0

DIM1=$(fslval "${input_file_DN}" dim1)
DIM2=$(fslval "${input_file_DN}" dim2)
DIM3=$(fslval "${input_file_DN}" dim3)

NVOX=$((DIM1 * DIM2 * DIM3))

echo "Original matrix: ${DIM1} x ${DIM2} x ${DIM3}"
echo "Original voxel count: ${NVOX}"

# Default Atropos inputs (unchanged for standard ULF images)
ATROPOS_IMAGE="${input_file_DN}"
ATROPOS_MASK="${WORK_DIR}/native_brain_mask_dil.nii.gz"
ATROPOS_PRIORS="${WORK_DIR}/prior%d_scale.nii.gz"
ATROPOS_PREFIX="${WORK_DIR}/ants_atropos_"

if (( NVOX >= CROP_THRESHOLD )); then

    CROP_ENABLED=1
    CROP_DIR="${WORK_DIR}/atropos_cropped"
    mkdir -p "${CROP_DIR}"

    echo "Large image matrix detected: conditional cropping enabled"

    # Check that the dilated mask is not empty
    MASK_VOXELS=$(fslstats "${ATROPOS_MASK}" -V | awk '{print $1}')

    if (( MASK_VOXELS == 0 )); then
        echo "ERROR: Dilated brain mask is empty"
        exit 1
    fi

    # Extract bounding box of dilated brain mask
    read -r XMIN XSIZE YMIN YSIZE ZMIN ZSIZE TMIN TSIZE \
        <<< "$(fslstats "${ATROPOS_MASK}" -w)"

    # Extract native voxel dimensions
    PIXDIM1=$(fslval "${input_file_DN}" pixdim1)
    PIXDIM2=$(fslval "${input_file_DN}" pixdim2)
    PIXDIM3=$(fslval "${input_file_DN}" pixdim3)

    # Convert physical margin to voxels, rounding up
    margin_voxels() {
        awk -v margin="${CROP_MARGIN_MM}" -v spacing="$1" \
            'BEGIN {
                v = margin / spacing
                print int(v) + (v > int(v))
            }'
    }

    MX=$(margin_voxels "${PIXDIM1}")
    MY=$(margin_voxels "${PIXDIM2}")
    MZ=$(margin_voxels "${PIXDIM3}")

    # Calculate bounding box including margin
    XSTART=$((XMIN - MX))
    YSTART=$((YMIN - MY))
    ZSTART=$((ZMIN - MZ))

    XEND=$((XMIN + XSIZE + MX))
    YEND=$((YMIN + YSIZE + MY))
    ZEND=$((ZMIN + ZSIZE + MZ))

    # Restrict cropping to original image boundaries
    if (( XSTART < 0 )); then XSTART=0; fi
    if (( YSTART < 0 )); then YSTART=0; fi
    if (( ZSTART < 0 )); then ZSTART=0; fi

    if (( XEND > DIM1 )); then XEND=${DIM1}; fi
    if (( YEND > DIM2 )); then YEND=${DIM2}; fi
    if (( ZEND > DIM3 )); then ZEND=${DIM3}; fi

    # Cropped matrix dimensions
    CX=$((XEND - XSTART))
    CY=$((YEND - YSTART))
    CZ=$((ZEND - ZSTART))

    CROPPED_NVOX=$((CX * CY * CZ))

    echo "Cropping margin: ${CROP_MARGIN_MM} mm"
    echo "Cropping start: ${XSTART} ${YSTART} ${ZSTART}"
    echo "Cropped matrix: ${CX} x ${CY} x ${CZ}"
    echo "Cropped voxel count: ${CROPPED_NVOX}"

    awk -v original="${NVOX}" -v cropped="${CROPPED_NVOX}" \
        'BEGIN {
            printf "Matrix reduction: %.2f%%\n",
            100 * (1 - cropped / original)
        }'

    # Apply identical cropping to all Atropos inputs
    crop_image() {
        fslroi "$1" "$2" \
            "${XSTART}" "${CX}" \
            "${YSTART}" "${CY}" \
            "${ZSTART}" "${CZ}"
    }

    # Crop denoised anatomical image
    crop_image \
        "${input_file_DN}" \
        "${CROP_DIR}/DN.nii.gz"

    # Crop dilated brain mask
    crop_image \
        "${WORK_DIR}/native_brain_mask_dil.nii.gz" \
        "${CROP_DIR}/native_brain_mask_dil.nii.gz"

    # Crop spatial priors
    for i in 1 2 3; do
        crop_image \
            "${WORK_DIR}/prior${i}_scale.nii.gz" \
            "${CROP_DIR}/prior${i}_scale.nii.gz"
    done

    # Verify that all mask voxels have been retained
    CROPPED_MASK_VOXELS=$(
        fslstats "${CROP_DIR}/native_brain_mask_dil.nii.gz" \
            -V | awk '{print $1}'
    )

    if [[ "${MASK_VOXELS}" != "${CROPPED_MASK_VOXELS}" ]]; then
        echo "ERROR: Brain mask voxel count changed after cropping"
        exit 1
    fi

    echo "QC passed: all brain mask voxels retained"

    # Update Atropos input paths
    ATROPOS_IMAGE="${CROP_DIR}/DN.nii.gz"
    ATROPOS_MASK="${CROP_DIR}/native_brain_mask_dil.nii.gz"
    ATROPOS_PRIORS="${CROP_DIR}/prior%d_scale.nii.gz"
    ATROPOS_PREFIX="${CROP_DIR}/ants_atropos_"

else

    echo "Standard image matrix: cropping disabled"
    echo "Using original segmentation workflow"

fi

# Run AtroposN4 with original segmentation parameters
echo "Starting AtroposN4: $(date)"

antsAtroposN4.sh -d 3 \
  -a "${ATROPOS_IMAGE}" \
  -x "${ATROPOS_MASK}" \
  -p "${ATROPOS_PRIORS}" \
  -c 3 -y 1 -y 2 \
  -w 0.3 \
  -r '[0.4,1x1x1]' \
  -g 0 -u 0 \
  -o "${ATROPOS_PREFIX}"

echo "Finished AtroposN4: $(date)"

# Restore cropped posteriors to original native image grid
if (( CROP_ENABLED == 1 )); then

    echo "Restoring posteriors to original native space"

    for i in 1 2 3; do

        CROPPED_POSTERIOR="${CROP_DIR}/ants_atropos_SegmentationPosteriors${i}.nii.gz"

        NATIVE_POSTERIOR="${WORK_DIR}/ants_atropos_SegmentationPosteriors${i}.nii.gz"

        test -s "${CROPPED_POSTERIOR}"

        antsApplyTransforms -d 3 \
            -i "${CROPPED_POSTERIOR}" \
            -r "${input_file_DN}" \
            -o "${NATIVE_POSTERIOR}" \
            -n NearestNeighbor \
            -t identity \
            --default-value 0

        echo "Restored posterior ${i} to original matrix"

    done

fi

# Verify that all required posterior images exist
for i in 1 2 3; do
    test -s "${WORK_DIR}/ants_atropos_SegmentationPosteriors${i}.nii.gz"
done

sync

echo -e "\n Past Atropos segmentation step "

sleep 3

# Define posterior images from Atropos segmentation (segmentation in native space with 3 priors)
Posterior1=${WORK_DIR}/ants_atropos_SegmentationPosteriors1.nii.gz
Posterior2=${WORK_DIR}/ants_atropos_SegmentationPosteriors2.nii.gz
Posterior3=${WORK_DIR}/ants_atropos_SegmentationPosteriors3.nii.gz


echo -e "\n --- Step 4: Hello MDR, time to refine segmentations --- "
#Refine segmentations to extract ventricles
fslmaths ${Posterior2} -mul ${WORK_DIR}/ventricles_mask_0p55mm.nii.gz ${WORK_DIR}/ventricles_mask_mul
fslmerge -t ${WORK_DIR}/merged_priors.nii.gz ${Posterior1} ${Posterior2} ${WORK_DIR}/ventricles_mask_mul.nii.gz ${Posterior3}
sync
fslmaths ${WORK_DIR}/merged_priors.nii.gz -Tmean -mul 4 ${WORK_DIR}/merged_priors_Tsum
fslmaths ${WORK_DIR}/merged_priors_Tsum.nii.gz -thr 1.1 -bin ${WORK_DIR}/subtractmask
fslmaths ${Posterior2} -mul ${WORK_DIR}/subtractmask ${WORK_DIR}/ventricles
fslmaths ${Posterior2} -sub ${WORK_DIR}/ventricles.nii.gz ${WORK_DIR}/csf
fslmaths ${native_brain_mask} -mul 0 ${WORK_DIR}/zero_filled_image.nii.gz
fslmerge -t ${WORK_DIR}/merged_priors.nii.gz ${WORK_DIR}/zero_filled_image.nii.gz ${Posterior1} ${WORK_DIR}/csf.nii.gz ${WORK_DIR}/ventricles.nii.gz ${Posterior3}
sync
fslmaths ${WORK_DIR}/merged_priors.nii.gz -Tmaxn ${WORK_DIR}/temp_atlas.nii.gz #total tissue, csf, ventricles

# Short pause of 3 seconds
sleep 3

echo -e "\n --- Step 5: Build the final segmentation atlas --- "
#Extract subcortical GM
if fslmaths ${WORK_DIR}/temp_atlas.nii.gz -thr 1 -uthr 1 -mul ${WORK_DIR}/BCP_mask_padded_0p55mm.nii.gz ${WORK_DIR}/sub_GM_mask_mul && \
  fslmaths ${WORK_DIR}/temp_atlas.nii.gz -add ${WORK_DIR}/sub_GM_mask_mul.nii.gz ${WORK_DIR}/temp_atlas.nii.gz; then #total tissue, csf, ventricles, subcortical GM
  echo "Atlas with subcortical GM created successfully."
else
  echo "Error: Failed to create atlas with subcortical GM."
fi

sync

echo "Adding the cerebellum to the atlas..."
# Extract cerebellum and cerebellum CSF

if fslmaths ${WORK_DIR}/temp_atlas.nii.gz -thr 1 -uthr 2 -mul ${WORK_DIR}/cerebellum_mask_dilate_clean_padded_0p55mm.nii.gz ${WORK_DIR}/cerebellum_mask_mul && \
  fslmaths ${WORK_DIR}/cerebellum_mask_mul -thr 30 -uthr 30 ${WORK_DIR}/cerebellum.nii.gz && \
  fslmaths ${WORK_DIR}/temp_atlas.nii.gz -add ${WORK_DIR}/cerebellum ${WORK_DIR}/temp_atlas.nii.gz && \
  fslmaths ${WORK_DIR}/cerebellum_mask_mul -thr 60 -uthr 60 -div 60 -mul 30 ${WORK_DIR}/cerebellum_csf.nii.gz && \
  fslmaths ${WORK_DIR}/temp_atlas.nii.gz -add ${WORK_DIR}/cerebellum_csf ${WORK_DIR}/temp_atlas.nii.gz; then
  echo "Atlas with cerebellum created successfully."
else
  echo "Error: Failed to add cerebellum to the atlas."
fi

echo "Adding the brainstem to the atlas..."
#Extract the brainstem and brainstem csf

if fslmaths ${WORK_DIR}/temp_atlas.nii.gz -thr 1 -uthr 2 -mul ${WORK_DIR}/brainstem_mask_dilate_clean_padded_0p55mm.nii.gz ${WORK_DIR}/brainstem_mask_mul && \
  fslmaths ${WORK_DIR}/brainstem_mask_mul -thr 40 -uthr 40 ${WORK_DIR}/brainstem.nii.gz && \
  fslmaths ${WORK_DIR}/temp_atlas -add ${WORK_DIR}/brainstem ${WORK_DIR}/temp_atlas.nii.gz && \
  fslmaths ${WORK_DIR}/brainstem_mask_mul -thr 80 -uthr 80 -div 80 -mul 40 ${WORK_DIR}/brainstem_csf.nii.gz && \
  fslmaths ${WORK_DIR}/temp_atlas.nii.gz -add ${WORK_DIR}/brainstem_csf ${WORK_DIR}/Final_segmentation_atlas.nii.gz; then
  echo "Atlas with brainstem created successfully." 
#Supratentorial tissue, supratentorial csf, ventricles, subcortical GM (left/right caudate, putamen, thalamus, globus pallidus), cerebellum, cerebellum CSF, brainstem, brainstem CSF
else
  echo "Error: Failed to add brainstem to the atlas."
fi

echo "Adding the callosum to the atlas..."
# now extract the callosum
if fslmaths ${WORK_DIR}/Final_segmentation_atlas.nii.gz -thr 1 -uthr 1 -mul ${WORK_DIR}/callosum_mask_relabelled_padded_0p55mm.nii.gz ${WORK_DIR}/callosum_mask_mul && \
   fslmaths ${WORK_DIR}/Final_segmentation_atlas.nii.gz -add ${WORK_DIR}/callosum_mask_mul ${WORK_DIR}/Final_segmentation_atlas_with_callosum.nii.gz; then
   echo "Atlas with callosum created successfully." 
else
   echo "Error: Failed to create atlas with callosum."
fi

# Short pause of 3 seconds
sleep 3

#Slicer for QC
echo -e "\n --- Step 6: Run slicer and extract volume estimation from segmentations --- "
slicer ${native_bet_image} ${native_bet_image} -a ${WORK_DIR}/slicer_bet.png

slicer ${WORK_DIR}/Final_segmentation_atlas.nii.gz ${WORK_DIR}/Final_segmentation_atlas.nii.gz -a ${WORK_DIR}/slicer_seg1.png
pngappend ${WORK_DIR}/slicer_bet.png - ${WORK_DIR}/slicer_seg1.png ${WORK_DIR}/montage_final_segmentation_atlas.png

slicer ${WORK_DIR}/Final_segmentation_atlas_with_callosum.nii.gz ${WORK_DIR}/Final_segmentation_atlas_with_callosum.nii.gz -a ${WORK_DIR}/slicer_seg1.png
pngappend ${WORK_DIR}/slicer_bet.png - ${WORK_DIR}/slicer_seg1.png ${WORK_DIR}/montage_final_segmentation_atlas_with_callosum.png


# Extract volumes of segmentations
output_csv=${WORK_DIR}/All_volumes.csv
# Initialize the master CSV file with headers
echo "template_age supratentorial_tissue supratentorial_csf ventricles cerebellum cerebellum_csf brainstem brainstem_csf left_thalamus left_caudate left_putamen left_globus_pallidus right_thalamus right_caudate right_putamen right_globus_pallidus posterior_callosum mid_posterior_callosum central_callosum mid_anterior_callosum anterior_callosum icv" > "$output_csv"

atlas=${WORK_DIR}/Final_segmentation_atlas_with_callosum.nii.gz

# Extract volumes for each label
            supratentorial_general=$(fslstats ${atlas} -l 0.5 -u 1.5 -V | awk '{print $2}')
            supratentorial_csf=$(fslstats ${atlas} -l 1.5 -u 2.5 -V | awk '{print $2}')
            ventricles=$(fslstats ${atlas} -l 2.5 -u 3.5 -V | awk '{print $2}')
            cerebellum=$(fslstats ${atlas} -l 30.5 -u 31.5 -V | awk '{print $2}')
            cerebellum_csf=$(fslstats ${atlas} -l 31.5 -u 32.5 -V | awk '{print $2}')
            brainstem=$(fslstats ${atlas} -l 40.5 -u 41.5 -V | awk '{print $2}')
            brainstem_csf=$(fslstats ${atlas} -l 41.5 -u 42.5 -V | awk '{print $2}')
            left_thalamus=$(fslstats ${atlas} -l 16.5 -u 17.5 -V | awk '{print $2}')
            left_caudate=$(fslstats ${atlas} -l 17.5 -u 18.5 -V | awk '{print $2}')
            left_putamen=$(fslstats ${atlas} -l 18.5 -u 19.5 -V | awk '{print $2}')
            left_globus_pallidus=$(fslstats ${atlas} -l 19.5 -u 20.5 -V | awk '{print $2}')
            right_thalamus=$(fslstats ${atlas} -l 26.5 -u 27.5 -V | awk '{print $2}')
            right_caudate=$(fslstats ${atlas} -l 27.5 -u 28.5 -V | awk '{print $2}')
            right_putamen=$(fslstats ${atlas} -l 28.5 -u 29.5 -V | awk '{print $2}')
            right_globus_pallidus=$(fslstats ${atlas} -l 29.5 -u 30.5 -V | awk '{print $2}')
            posterior_callosum=$(fslstats ${atlas} -l 7.5 -u 8.5 -V | awk '{print $2}')
            mid_posterior_callosum=$(fslstats ${atlas} -l 8.5 -u 9.5 -V | awk '{print $2}')
            central_callosum=$(fslstats ${atlas} -l 9.5 -u 10.5 -V | awk '{print $2}')
            mid_anterior_callosum=$(fslstats ${atlas} -l 10.5 -u 11.5 -V | awk '{print $2}')
            anterior_callosum=$(fslstats ${atlas} -l 11.5 -u 12.5 -V | awk '{print $2}')

            # Calculate supratentorial tissue volume (include all relevant regions)
            supratentorial_tissue=$(awk "BEGIN {print $supratentorial_general + $left_thalamus + $left_caudate + $left_putamen + $left_globus_pallidus + $right_thalamus + $right_caudate + $right_putamen + $right_globus_pallidus + $posterior_callosum + $mid_posterior_callosum + $central_callosum + $mid_anterior_callosum + $anterior_callosum}")
            # Calculate ICV
            icv=$(awk "BEGIN {print $supratentorial_tissue + $supratentorial_csf + $ventricles + $cerebellum + $cerebellum_csf + $brainstem + $brainstem_csf}")


echo "$age $supratentorial_tissue $supratentorial_csf $ventricles $cerebellum $cerebellum_csf $brainstem $brainstem_csf $left_thalamus $left_caudate $left_putamen $left_globus_pallidus $right_thalamus $right_caudate $right_putamen $right_globus_pallidus $posterior_callosum $mid_posterior_callosum $central_callosum $mid_anterior_callosum $anterior_callosum $icv" >> "$output_csv"

echo "Volumes extracted and saved to $output_csv"










