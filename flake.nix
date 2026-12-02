{
  description = "Tunwisp VPN core and shared frontend client";

  outputs = { self }: {
    nixosModules.default = import ./default.nix;
  };
}
