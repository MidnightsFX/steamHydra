tag=0.11.0

# echo 'Updating packaged ModDB'
# rspec -t update_moddb
rake build
# Without these the base image and apt upgrade come from the build cache, and security updates are missed.
docker build . --pull --no-cache -t midnightsfx/steamhydra-valheim:${tag}

docker push midnightsfx/steamhydra-valheim:${tag}
