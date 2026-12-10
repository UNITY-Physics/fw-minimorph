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
echo -e "\n --- Step 3: Segmenting images --- "
fslmaths ${native_brain_mask} -dilM ${WORK_DIR}/native_brain_mask_dil.nii.gz
sync

# Conditionally downsample high-resolution images for N4-Atropos only.
# Keep native-resolution registration, masks, atlas and volume extraction.
ATROPOS_INPUT="${input_file_DN}"
ATROPOS_MASK="${WORK_DIR}/native_brain_mask_dil.nii.gz"
ATROPOS_PRIORS="${WORK_DIR}/prior%d_scale.nii.gz"
ATROPOS_PREFIX="${WORK_DIR}/ants_atropos_"
RESAMPLE_ATROPOS=0

# The KHULA 3T example was 1 mm isotropic (144 x 256 x 256).
# Only downsample large images with no axis coarser than 1 mm.
read -r DX DY DZ <<< "$(fslval "${input_file_DN}" pixdim1) $(fslval "${input_file_DN}" pixdim2) $(fslval "${input_file_DN}" pixdim3)"
NX=$(fslval "${input_file_DN}" dim1)
NY=$(fslval "${input_file_DN}" dim2)
NZ=$(fslval "${input_file_DN}" dim3)
NVOX=$((NX * NY * NZ))
echo "Native grid: ${NX} x ${NY} x ${NZ}; spacing: ${DX} x ${DY} x ${DZ} mm; voxels: ${NVOX}"

if awk -v x="$DX" -v y="$DY" -v z="$DZ" -v n="$NVOX" \
    'BEGIN {exit !(n > 10000000 && x <= 1.000001 && y <= 1.000001 && z <= 1.000001 && (x < 0.999999 || y < 0.999999 || z < 0.999999))}'; then
    RESAMPLE_ATROPOS=1
    ATROPOS_INPUT="${WORK_DIR}/DN_1mm.nii.gz"
    ATROPOS_MASK="${WORK_DIR}/native_brain_mask_dil_1mm.nii.gz"
    ATROPOS_PRIORS="${WORK_DIR}/prior%d_scale_1mm.nii.gz"
    ATROPOS_PREFIX="${WORK_DIR}/ants_atropos_1mm_"

    echo "Downsampling N4-Atropos inputs to 1 mm isotropic"
    # Smooth before downsampling; add one voxel to avoid truncating the FOV.
    ResampleImageBySpacing 3 "${input_file_DN}" "${ATROPOS_INPUT}" 1 1 1 1 1 0

    # Use exactly the same physical grid for mask and probability priors.
    antsApplyTransforms -d 3 -i "${WORK_DIR}/native_brain_mask_dil.nii.gz" \
        -r "${ATROPOS_INPUT}" -o "${ATROPOS_MASK}" -n NearestNeighbor -t identity
    for i in 1 2 3; do
        antsApplyTransforms -d 3 -i "${WORK_DIR}/prior${i}_scale.nii.gz" \
            -r "${ATROPOS_INPUT}" -o "${WORK_DIR}/prior${i}_scale_1mm.nii.gz" \
            -n Linear -t identity
    done
    echo "Atropos processing grid:"
    fslinfo "${ATROPOS_INPUT}"
else
    echo "Keeping native-resolution N4-Atropos inputs"
fi

sync
echo "Starting AtroposN4: $(date)"

antsAtroposN4.sh -d 3 \
  -a "${ATROPOS_INPUT}" \
  -x "${ATROPOS_MASK}" \
  -p "${ATROPOS_PRIORS}" \
  -c 3 -y 1 \
  -w 0.3 \
  -o "${ATROPOS_PREFIX}"

echo "Finished AtroposN4: $(date)"

# Restore continuous posteriors to the native grid BEFORE atlas construction.
if [[ "$RESAMPLE_ATROPOS" == 1 ]]; then
    echo "Returning Atropos posteriors to the native grid"
    for i in 1 2 3; do
        test -s "${ATROPOS_PREFIX}SegmentationPosteriors${i}.nii.gz"
        antsApplyTransforms -d 3 \
            -i "${ATROPOS_PREFIX}SegmentationPosteriors${i}.nii.gz" \
            -r "${native_bet_image}" \
            -o "${WORK_DIR}/ants_atropos_SegmentationPosteriors${i}.nii.gz" \
            -n Linear -t identity
        fslmaths "${WORK_DIR}/ants_atropos_SegmentationPosteriors${i}.nii.gz" \
            -max 0 -min 1 -mas "${WORK_DIR}/native_brain_mask_dil.nii.gz" \
            "${WORK_DIR}/ants_atropos_SegmentationPosteriors${i}.nii.gz"
    done
    # Linear interpolation near the mask boundary can reduce the posterior sum.
    # Renormalize supported voxels; keep unsupported voxels at zero.
    fslmaths "${WORK_DIR}/ants_atropos_SegmentationPosteriors1.nii.gz" \
        -add "${WORK_DIR}/ants_atropos_SegmentationPosteriors2.nii.gz" \
        -add "${WORK_DIR}/ants_atropos_SegmentationPosteriors3.nii.gz" \
        -max 0.000001 "${WORK_DIR}/atropos_native_posterior_sum.nii.gz"
    for i in 1 2 3; do
        fslmaths "${WORK_DIR}/ants_atropos_SegmentationPosteriors${i}.nii.gz" \
            -div "${WORK_DIR}/atropos_native_posterior_sum.nii.gz" \
            "${WORK_DIR}/ants_atropos_SegmentationPosteriors${i}.nii.gz"
    done
    # Also restore the hard segmentation for compatibility with existing work files.
    test -s "${ATROPOS_PREFIX}Segmentation.nii.gz"
    antsApplyTransforms -d 3 -i "${ATROPOS_PREFIX}Segmentation.nii.gz" \
        -r "${native_bet_image}" -o "${WORK_DIR}/ants_atropos_Segmentation.nii.gz" \
        -n NearestNeighbor -t identity
    fslmaths "${WORK_DIR}/ants_atropos_Segmentation.nii.gz" \
        -mas "${WORK_DIR}/native_brain_mask_dil.nii.gz" \
        "${WORK_DIR}/ants_atropos_Segmentation.nii.gz"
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
