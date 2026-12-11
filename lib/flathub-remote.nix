{
  metadata = {
    name = "flathub";
    url = "https://dl.flathub.org/repo/";
    collectionId = "org.flathub.Stable";
    gpgKeySha256 = builtins.hashFile "sha256" ./flathub.gpg;
  };
  gpgKey = ./flathub.gpg;
}
