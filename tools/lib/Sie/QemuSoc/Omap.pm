package Sie::QemuSoc::Omap;

use warnings;
use strict;
use Sie::QemuSoc;
use Sie::Utils;

# The SoC tables in hw/ti/soc/omap310.
sub generate {
	my ($qemu_root, @cpus) = @_;
	my @chips = grep { $_->{soc}->{sram} } @cpus;
	die "No OMAP config describes a QEMU SoC" if !@chips;

	my $chips = "#include \"qemu/osdep.h\"\n#include \"chip.h\"\n\n";
	$chips .= genChip($_) for @chips;
	writeSource("$qemu_root/hw/ti/soc/omap310/chips.c", $chips);
}

sub genChip {
	my ($cpu_meta) = @_;
	my $cpu = $cpu_meta->{name};
	my $str = "";

	my @order = getRealizeOrder($cpu_meta, {}, "CLKM", { TIPB_CK => 1 });
	my %realized = map { $_ => 1 } @order;

	my @modules;
	for my $name (@order) {
		my $module = $cpu_meta->{modules}->{$name};
		my $var = lc("${cpu}_$module->{name}");
		my @irqs = map { $module->{irqs}->{$_} } grep { exists $module->{irqs}->{$_} } @{$module->{irqs_needed}};
		$str .= "static const int ${var}_irqs[] = { ".join(", ", @irqs)." };\n\n" if @irqs;
		push @modules, [
			cString($module->{name}).",",
			cString($module->{qemu}).",",
			sprintf("0x%08X,", $module->{base}),
			cString($module->{clock}).",",
			@irqs ? "${var}_irqs," : "NULL,",
			@irqs ? "ARRAY_SIZE(${var}_irqs)" : "0",
		];
	}
	$str .= "static const Omap310ChipModule ${cpu}_modules[] = {\n";
	$str .= printTable(\@modules, "\t{ ", " },");
	$str .= "};\n\n";

	my @dedicated_pins;
	for my $pin_name (sort keys %{$cpu_meta->dedicatedPins()}) {
		my ($module_name, $line) = split(/:/, $cpu_meta->dedicatedPins()->{$pin_name});
		my $module = $cpu_meta->{modules}->{$module_name};
		die "Unknown module $module_name for pin $pin_name" if !$module;
		die "GPIO line $line not found in $module_name" if !grep { $_ eq $line } @{$module->{gpio_lines}};
		push @dedicated_pins, [
			cString($pin_name).",", cString($module_name).",", cString($line).",",
			"OMAP310_PULL_".uc($module->{gpio_line_pulls}->{$line} // "none"),
		];
	}
	$str .= "static const Omap310ChipDedicatedPin ${cpu}_dedicated_pins[] = {\n";
	$str .= printTable(\@dedicated_pins, "\t{ ", " },");
	$str .= "};\n\n";

	my @mmio;
	for my $mmio (@{$cpu_meta->{soc_wiring}->{mmio} // []}) {
		die "Invalid .mmio in $cpu.cfg: @$mmio" if @$mmio != 3 || !$realized{$mmio->[0]};
		push @mmio, [cString($mmio->[0]).",", parseAnyInt($mmio->[1]).",", sprintf("0x%08X", parseAnyInt($mmio->[2]))];
	}
	$str .= "static const Omap310ChipMmio ${cpu}_mmio[] = {\n";
	$str .= printTable(\@mmio, "\t{ ", " },");
	$str .= "};\n\n";

	my @wires = getWires($cpu_meta, \%realized, "OMAP310_CHIP_");
	$str .= "static const Omap310ChipWire ${cpu}_wires[] = {\n";
	$str .= printTable(\@wires, "\t{ ", " },");
	$str .= "};\n\n";

	my ($sram_base, $sram_size) = map { parseAnyInt($_) } @{socValue($cpu_meta, "sram", 2)};
	$str .= "const Omap310Chip ${cpu}_chip = {\n";
	$str .= sprintf("\t.sram_base = 0x%08X,\n", $sram_base);
	$str .= sprintf("\t.sram_size = 0x%X,\n", $sram_size);
	$str .= "\t.modules = ${cpu}_modules,\n";
	$str .= "\t.modules_count = ARRAY_SIZE(${cpu}_modules),\n";
	$str .= "\t.dedicated_pins = ${cpu}_dedicated_pins,\n";
	$str .= "\t.dedicated_pins_count = ARRAY_SIZE(${cpu}_dedicated_pins),\n";
	$str .= "\t.mmio = ${cpu}_mmio,\n";
	$str .= "\t.mmio_count = ARRAY_SIZE(${cpu}_mmio),\n";
	$str .= "\t.wires = ${cpu}_wires,\n";
	$str .= "\t.wires_count = ARRAY_SIZE(${cpu}_wires),\n";
	$str .= "};\n\n";
	return $str;
}

1;
