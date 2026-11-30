# TP4 — Bridges, VLAN et VRF

[Sujet PDF](../../TP4_bridges_vlan.pdf) · [Grille PDF](../../supports/TP4_grille_preuves.pdf) · [Grille CSV](../../supports/TP4_grille_preuves.csv)

Prérequis : VM Linux x86-64 dédiée, droits `sudo`, support VRF,
`bash`, `ip`, `bridge`, `ping`, `sysctl` et `flock` installés.

Depuis `tps/lab/`, préparer la maquette :

```bash
sudo bash bridges_vlan/lab.sh setup
sudo bash bridges_vlan/lab.sh check
```

Suivre ensuite le sujet pour les expériences et le déclenchement de l'incident.
Ne pas relancer `setup` ou `reset` pendant le diagnostic.

En fin de TP, sauvegarder les preuves, arrêter les captures puis nettoyer :

```bash
sudo bash bridges_vlan/lab.sh reset
```
