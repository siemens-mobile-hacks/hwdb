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

	$str .= genPads($cpu_meta);

	my @mmio;
	for my $mmio (@{$cpu_meta->{soc_wiring}->{mmio} // []}) {
		die "Invalid .mmio in $cpu.cfg: @$mmio" if @$mmio != 3 || !$realized{$mmio->[0]};
		push @mmio, [cString($mmio->[0]).",", parseAnyInt($mmio->[1]).",", sprintf("0x%08X", parseAnyInt($mmio->[2]))];
	}
	$str .= "static const Omap310ChipMmio ${cpu}_mmio[] = {\n";
	$str .= printTable(\@mmio, "\t{ ", " },");
	$str .= "};\n\n";

	my @props;
	for my $prop (@{$cpu_meta->{soc_wiring}->{prop} // []}) {
		die "Invalid .prop in $cpu.cfg: @$prop" if @$prop != 3 || !$realized{$prop->[0]};
		push @props, [cString($prop->[0]).",", cString($prop->[1]).",", cString($prop->[2])];
	}
	$str .= "static const Omap310ChipProp ${cpu}_props[] = {\n";
	$str .= printTable(\@props, "\t{ ", " },");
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
	$str .= "\t.pads = ${cpu}_pads,\n";
	$str .= "\t.pads_count = ARRAY_SIZE(${cpu}_pads),\n";
	$str .= "\t.mmio = ${cpu}_mmio,\n";
	$str .= "\t.mmio_count = ARRAY_SIZE(${cpu}_mmio),\n";
	$str .= "\t.props = ${cpu}_props,\n";
	$str .= "\t.props_count = ARRAY_SIZE(${cpu}_props),\n";
	$str .= "\t.wires = ${cpu}_wires,\n";
	$str .= "\t.wires_count = ARRAY_SIZE(${cpu}_wires),\n";
	$str .= "};\n\n";
	return $str;
}

# The register offset and shift of field $field_name of a CONFIG register.
sub findConfigField {
	my ($cpu_meta, $field_name) = @_;
	for my $reg (values %{$cpu_meta->{modules}->{CONFIG}->{regs}}) {
		my $field = $reg->{fields}->{$field_name};
		return ($reg->{start}, $field->{start}, $field->{size}) if $field;
	}
	die "Unknown CONFIG field $field_name";
}

# The pads of the pins that CONFIG multiplexes or pulls, with the functions of the modelled modules.
sub genPads {
	my ($cpu_meta) = @_;
	my $cpu = $cpu_meta->{name};
	my $str = "";
	my %used_signals;

	my @pads;
	for my $pad (@{$cpu_meta->pads()}) {
		my $var = lc("${cpu}_pad_$pad->{name}");
		my ($mux_offset, $mux_shift, $mux_size) = $pad->{mux} ? findConfigField($cpu_meta, $pad->{mux}) : (-1, 0, 0);
		my ($pulldown_offset, $pulldown_bit) = $pad->{pulldown} ? findConfigField($cpu_meta, $pad->{pulldown}) : (-1, 0);
		my $low_modes = 0;
		my @functions;
		for my $mode (@{$pad->{modes}}) {
			die "Pad $pad->{name}: mode $mode->{value} does not fit $pad->{mux}"
				if $pad->{mux} && $mode->{value} >= (1 << $mux_size);
			$low_modes |= 1 << $mode->{value} if $mode->{kind} eq "low";
			next if $mode->{kind} ne "signal";

			my $target = $cpu_meta->padSignals()->{$mode->{signal}};
			next if !$target;
			$used_signals{$mode->{signal}} = 1;
			my ($module_name, $line) = split(/:/, $target);
			my $module = $cpu_meta->{modules}->{$module_name};
			die "Unknown module $module_name for pad signal $mode->{signal}" if !$module;
			die "GPIO line $line not found in $module_name" if !grep { $_ eq $line } @{$module->{gpio_lines}};
			my @directions = (($mode->{type} =~ /I/ ? "PIN_PAD_INPUT" : ()), ($mode->{type} =~ /O/ ? "PIN_PAD_OUTPUT" : ()));
			push @functions, [
				"$mode->{value},", cString($module_name).",", cString($line).",", join(" | ", @directions).",",
				$mode->{deselected} // "-1",
			];
		}
		if (@functions) {
			$str .= "static const Omap310ChipPadFunction ${var}_functions[] = {\n";
			$str .= printTable(\@functions, "\t{ ", " },");
			$str .= "};\n\n";
		}
		my $pull = !$pad->{pull} ? "NONE" : $pad->{pull} =~ /^PU/ ? "UP" : "DOWN";
		push @pads, [
			cString($pad->{name}).",", "$mux_offset,", "$mux_shift,", "$pulldown_offset,", "$pulldown_bit,",
			"PIN_PAD_PULL_$pull,", sprintf("0x%02X,", $low_modes),
			@functions ? "${var}_functions," : "NULL,", @functions ? "ARRAY_SIZE(${var}_functions)" : "0",
		];
	}
	for my $signal (sort keys %{$cpu_meta->padSignals()}) {
		die "Pad signal $signal is on no pad" if !$used_signals{$signal};
	}
	$str .= "static const Omap310ChipPad ${cpu}_pads[] = {\n";
	$str .= printTable(\@pads, "\t{ ", " },");
	$str .= "};\n\n";
	return $str;
}

1;
