package Sie::QemuDsp::IfxTeak;

use warnings;
use strict;
use Sie::QemuSoc;
use Sie::Utils;

# The DSP configurations in hw/ifx/dsp, one per DSP hardware version of dsp/ifx-teak.
sub generate {
	my ($qemu_root, @cpus) = @_;

	# Each DSP hardware version is described once; the SoCs that use it carry the same description.
	my %dsps = map { (sprintf("%04X", $_->dspHardwareVersion()) => $_) } @cpus;
	die "No SoC config uses an ifx-teak DSP" if !%dsps;

	my $dsp_configs = "#include \"qemu/osdep.h\"\n#include \"config.h\"\n#include \"peripheral/regs.h\"\n\n";
	$dsp_configs .= genDspConfig($_, $dsps{$_}) for sort keys %dsps;
	$dsp_configs .= "const IfxDspConfig *ifx_dsp_config_find(uint16_t hardware_version) {\n";
	$dsp_configs .= "\tswitch (hardware_version) {\n";
	for my $version (sort keys %dsps) {
		$dsp_configs .= sprintf("\t\tcase 0x%s:\n\t\t\treturn &dsp_%s_config;\n", $version, lc($version));
	}
	$dsp_configs .= "\t\tdefault:\n\t\t\treturn NULL;\n\t}\n}\n";
	writeSource("$qemu_root/hw/ifx/dsp/configs.c", $dsp_configs);
}

sub getDspMemory {
	my ($cpu_meta, $space, $name) = @_;
	my @matches = grep { $_->{space} eq $space && $_->{name} eq $name } @{$cpu_meta->dspMemory()};
	die "Missing $cpu_meta->{name} DSP $space:$name memory" if @matches != 1;
	return $matches[0];
}

sub getDspPages {
	my ($cpu_meta, $space, $prefix) = @_;
	my @pages = grep { $_->{space} eq $space && $_->{name} =~ /^\Q$prefix\E\d+$/ } @{$cpu_meta->dspMemory()};
	@pages = sort { $a->{page} <=> $b->{page} } @pages;
	for (my $i = 0; $i < @pages; $i++) {
		die "Invalid $cpu_meta->{name} DSP $space:$prefix page index" if $pages[$i]->{page} != $i;
	}
	return @pages;
}

# The wires and the properties of the .cfg file with the module clock of each block and the ID that the block DSP reports.
# EXT is the boundary of the DSP, CORE is the processor.
sub getDspWiring {
	my ($version, $cpu_meta, @modules) = @_;
	my %wiring = %{$cpu_meta->{dsp_wiring}};
	my @module_clocks = map { ["EXT:$_->{clock}", "$_->{name}:CLK"] } @modules;
	$wiring{clock} = [@module_clocks, @{$wiring{clock} // []}];
	$wiring{property} = [["DSP", "id", "0x$version"], @{$wiring{property} // []}];

	my %blocks = map { $_->{name} => 1 } @modules;
	my %devices = (%blocks, EXT => 1, CORE => 1);
	my $description = { name => $version, soc_wiring => \%wiring };
	return ([getWires($description, \%devices, "IFX_WIRE_")], [getProperties($description, \%blocks)]);
}

sub genDspConfig {
	my ($version, $cpu_meta) = @_;

	my $var = "dsp_".lc($version);
	my $program_rom = getDspMemory($cpu_meta, "P", "PROM_FIXED");
	my $x_ram = getDspMemory($cpu_meta, "D", "XRAM");
	my $shared_ram = getDspMemory($cpu_meta, "D", "SHARED_RAM");
	my $y_ram = getDspMemory($cpu_meta, "D", "YRAM");
	my @program_pages = getDspPages($cpu_meta, "P", "PROM_PAGE");
	my @data_pages = getDspPages($cpu_meta, "D", "DROM_PAGE");
	# A CPU without a fixed data ROM pages its whole data ROM window.
	my ($data_fixed) = grep { $_->{space} eq "D" && $_->{name} eq "DROM_FIXED" } @{$cpu_meta->dspMemory()};
	# A ROM without pages is a single bank.
	@program_pages = ($program_rom) if !@program_pages;
	@data_pages = ($data_fixed) if !@data_pages && $data_fixed;
	die "Missing DSP $version data ROM" if !@data_pages;
	my $data_rom_base = $data_fixed ? $data_fixed->{base} : $data_pages[0]->{base};

	my @modules = sort { $a->{base} <=> $b->{base} } values %{$cpu_meta->dspModules()};
	die "Missing DSP $version modules" if !@modules;
	my $registers = getDspMemory($cpu_meta, "D", "REGISTERS");

	my $str = "static const IfxDspPeripheralConfig ${var}_peripherals[] = {\n";
	my $module_end = $registers->{base};
	for my $module (@modules) {
		die "DSP $version module $module->{name} has no .qemu type" if !$module->{qemu};
		die "DSP $version module $module->{name} has no clock" if !$module->{clock};
		die "DSP $version module $module->{name} overlaps another module" if $module->{base} < $module_end;
		$module_end = $module->{base} + $module->{size};
		die "DSP $version module $module->{name} is outside of the registers"
			if $module_end > $registers->{base} + $registers->{size};
		my $memory = $module->{ram} ? getDspMemory($cpu_meta, "D", $module->{ram}) : undef;

		$str .= "\t{\n";
		$str .= "\t\t.name = \"$module->{name}\",\n";
		$str .= "\t\t.type = \"$module->{qemu}\",\n";
		$str .= sprintf("\t\t.base = 0x%04X,\n", $module->{base});
		$str .= sprintf("\t\t.size = 0x%04X,\n", $module->{size});
		if ($memory) {
			$str .= sprintf("\t\t.ram_base = 0x%04X,\n", $memory->{base});
			$str .= sprintf("\t\t.ram_size = 0x%04X,\n", $memory->{size});
			$str .= "\t\t.ram_bits = $memory->{bits},\n";
			$str .= sprintf("\t\t.ram_period = 0x%04X,\n", $memory->{period}) if $memory->{period};
		}
		$str .= "\t\t.regs = &ifx_dsp_".lc($module->{definition})."_debug_regs,\n";
		$str .= "\t},\n";
	}
	$str .= "};\n\n";

	my ($wires, $properties) = getDspWiring($version, $cpu_meta, @modules);
	$str .= "static const IfxWire ${var}_wires[] = {\n".printTable($wires, "\t{ ", " },")."};\n\n";
	$str .= "static const IfxProperty ${var}_properties[] = {\n".printTable($properties, "\t{ ", " },")."};\n\n";

	my @externals;
	for my $external (@{$cpu_meta->{dsp_wiring}->{external} // []}) {
		my ($name, $index) = @$external;
		die "Invalid .external in $version.cfg: @$external" if @$external != 2 || !$cpu_meta->dspModules()->{$name};
		push @externals, "\t{ ".cString($name).", $index },\n";
	}
	$str .= "static const IfxDspExternal ${var}_externals[] = {\n".join("", @externals)."};\n\n" if @externals;

	my @waits = map { sprintf("\t{ 0x%04X, 0x%04X, %u },\n", $_->{base}, $_->{size}, $_->{wait}) }
		grep { $_->{space} eq "D" && $_->{wait} } @{$cpu_meta->dspMemory()};
	$str .= "static const IfxDspWaitRegion ${var}_wait_regions[] = {\n".join("", @waits)."};\n\n" if @waits;

	$str .= "static const IfxDspConfig ${var}_config = {\n";
	$str .= "\t.name = \"$version\",\n";
	$str .= sprintf("\t.program_rom_base = 0x%04X,\n", $program_rom->{base});
	$str .= sprintf("\t.program_bank_base = 0x%04X,\n", $program_pages[0]->{base});
	$str .= sprintf("\t.program_bank_count = %u,\n", scalar(@program_pages));
	$str .= sprintf("\t.data_rom_base = 0x%04X,\n", $data_rom_base);
	$str .= sprintf("\t.data_bank_base = 0x%04X,\n", $data_pages[0]->{base});
	$str .= sprintf("\t.data_bank_size = 0x%04X,\n", $data_pages[0]->{size});
	$str .= sprintf("\t.data_bank_count = %u,\n", scalar(@data_pages));
	$str .= sprintf("\t.x_ram_size = 0x%04X,\n", $x_ram->{size});
	$str .= sprintf("\t.shared_base = 0x%04X,\n", $shared_ram->{base});
	$str .= sprintf("\t.shared_size = 0x%04X,\n", $shared_ram->{size});
	$str .= sprintf("\t.y_space_base = 0x%04X,\n", $y_ram->{base});
	$str .= sprintf("\t.mmio_base = 0x%04X,\n", $registers->{base});
	$str .= sprintf("\t.mmio_size = 0x%04X,\n", $registers->{size});
	$str .= "\t.peripherals = ${var}_peripherals,\n";
	$str .= "\t.peripheral_count = ARRAY_SIZE(${var}_peripherals),\n";
	$str .= "\t.wires = ${var}_wires,\n";
	$str .= "\t.wire_count = ARRAY_SIZE(${var}_wires),\n";
	$str .= "\t.properties = ${var}_properties,\n";
	$str .= "\t.property_count = ARRAY_SIZE(${var}_properties),\n";
	if (@externals) {
		$str .= "\t.externals = ${var}_externals,\n";
		$str .= "\t.external_count = ARRAY_SIZE(${var}_externals),\n";
	}
	if (@waits) {
		$str .= "\t.wait_regions = ${var}_wait_regions,\n";
		$str .= "\t.wait_region_count = ARRAY_SIZE(${var}_wait_regions),\n";
	}
	$str .= "};\n\n";
	return $str;
}

1;
