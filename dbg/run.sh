#!/bin/bash
cd test; ls sim_build/gl; grep -m3 -n "#0.1" sim_build/gl/cells.v; grep -c . sim_build/gl/cells.v
