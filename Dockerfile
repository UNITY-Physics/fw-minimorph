# Start from the FreeSurfer 8.0.1 base image
FROM nialljb/freesurfer-centos9:0.0.1


# shell settings
WORKDIR /freesurfer

# configure flywheel
# Setup environment for Docker image
ENV HOME=/root/
ENV FLYWHEEL="/flywheel/v0"
WORKDIR $FLYWHEEL
RUN mkdir -p $FLYWHEEL/input

# Copy the contents of the directory the Dockerfile is into the working directory of the to be container
COPY ./ $FLYWHEEL/

# Set non-interactive frontend to avoid prompts during installation
#ENV DEBIAN_FRONTEND=noninteractive

# Install Dev dependencies 
RUN dnf update -y && \
    dnf install -y unzip gzip wget && \
    dnf install epel-release -y && \
    dnf install ImageMagick -y && \
    dnf install -y tcsh && \
    dnf install -y hostname && \
    dnf install -y zip && \
    dnf clean all

RUN pip3 install fw-gear && \
    pip3 install flywheel-sdk && \
    pip3 install jsonschema && \
    pip3 install pandas  && \
    rm -rf /tmp/* /var/tmp/*

# Conda (/opt/conda), FSL (FSLDIR=/opt/conda) and ANTs are already provided by the base image
ENV CONDA_DIR=/opt/conda
ENV FSLDIR="/opt/conda"
ENV FSLOUTPUTTYPE=NIFTI_GZ
ENV ANTSPATH="/opt/conda/bin"
ENV PATH="/opt/conda/bin:${PATH}"

# Source FSL setup for interactive shells
RUN echo "source ${FSLDIR}/etc/fslconf/fsl.sh" >> /etc/bash.bashrc

# Verify installations
RUN antsRegistration --version && \
    flirt -version

############################

# Configure entrypoint
RUN bash -c 'chmod +wrx $FLYWHEEL/run.py' && \
    bash -c 'chmod +wrx $FLYWHEEL/app/*' && \
    bash -c 'chmod +wrx $FLYWHEEL/utils/*'
    
    
ENTRYPOINT ["python3","/flywheel/v0/run.py"] 
# Flywheel reads the config command over this entrypoint