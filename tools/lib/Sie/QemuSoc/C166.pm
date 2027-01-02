package Sie::QemuSoc::C166;

use warnings;
use strict;
use Sie::QemuSoc;
use Sie::Utils;

my %GPIO_DIRECTIONS = (
	I	=> "PIN_PAD_INPUT",
	O	=> "PIN_PAD_OUTPUT",
	IO	=> "PIN_PAD_INPUT | PIN_PAD_OUTPUT",
);

my %IDLE_LEVELS = (
	""			=> -1,
	pullup		=> 1,
	pulldown	=> 0,
);

# The SoC tables in hw/ifx16/soc.
sub generate {
	my ($qemu_root, @cpus) = @_;

	my @chips = sort { $a->{name} cmp $b->{name} } @cpus;

	my $chips = "#include \"qemu/osdep.h\"\n#include \"brom-data.h\"\n#include \"chip.h\"\n\n";
	$chips .= genChip($_) for @chips;
	writeSource("$qemu_root/hw/ifx16/soc/chips.c", $chips);

	my $brom_data = "/* SPDX-License-Identifier: GPL-2.0-or-later */\n#pragma once\n#include <stdint.h>\n\n";
	$brom_data .= genBrom($_) for grep { $_->{soc}->{brom} } @chips;
	writeSource("$qemu_root/hw/ifx16/soc/brom-data.h", $brom_data);
}

sub genChip {
	my ($cpu_meta) = @_;
	my $cpu = $cpu_meta->{name};
	my $tables = "";
	my $chip = "const C166Chip ${cpu}_chip = {\n";

	my $add_table = sub {
		my ($field, $type, $rows) = @_;
		return if !@$rows;
		$tables .= genTable($type, "${cpu}_$field", $rows);
		$chip .= "\t.$field = ${cpu}_$field,\n";
		$chip .= "\t.${field}_count = ARRAY_SIZE(${cpu}_$field),\n";
	};

	if ($cpu_meta->{soc}->{cpu}) {
		$chip .= "\t.cpu_model = ".cString(socValue($cpu_meta, "cpu", 1)->[0]).",\n";
	}

	my @windows = map { [map { parseAnyInt($_) } @$_] } @{$cpu_meta->{soc_wiring}->{xbus_window} // []};
	$add_table->("xbus_windows", "C166ChipXbusWindow",
		[map { [sprintf("%d,", $_->[0]), sprintf("0x%04X,", $_->[1]), sprintf("0x%X", $_->[2])] } @windows]);
	$add_table->("constants", "C166ChipConstant", [getConstants($cpu_meta)]);

	my %realized;
	my @modules;
	for my $name (sort keys %{$cpu_meta->{modules}}) {
		my $module = $cpu_meta->{modules}->{$name};
		next if !$module->{qemu};
		$realized{$name} = 1;

		my $var = lc("${cpu}_${name}");
		my @irqs = map { $module->{irqs}->{$_} } grep { exists $module->{irqs}->{$_} } @{$module->{irqs_needed}};

		$tables .= genTable("C166ChipMmio", "${var}_mmio", [getRegisters($cpu_meta, $module)]);
		$tables .= "static const int ${var}_irqs[] = { ".join(", ", @irqs)." };\n\n" if @irqs;
		push @modules, [
			cString($name).",",
			cString($module->{qemu}).",",
			sprintf("0x%04X,", $module->{type} eq 'IP' ? 0 : $module->{id}),
			"$module->{width},",
			cString($module->{clock}).",",
			"${var}_mmio,",
			"ARRAY_SIZE(${var}_mmio),",
			@irqs ? "${var}_irqs," : "NULL,",
			@irqs ? "ARRAY_SIZE(${var}_irqs)" : "0",
		];
	}
	$add_table->("modules", "C166ChipModule", \@modules);

	my @gpio_names = $realized{PORT} ? getSortedKeys($cpu_meta->gpios(), 'id') : ();
	$add_table->("pads", "C166ChipPad", [map { [cString($_)] } @gpio_names]);
	$add_table->("gpios", "C166ChipGpioFunction", [map { getGpioFunctions($cpu_meta, $_, \%realized) } @gpio_names]);
	$add_table->("dedicated_pins", "C166ChipDedicatedPin", [getDedicatedPins($cpu_meta)]);
	$add_table->("properties", "IfxProperty", [getProperties($cpu_meta, \%realized)]);
	$add_table->("wires", "IfxWire", [getWires($cpu_meta, \%realized, "IFX_WIRE_")]);

	if ($cpu_meta->{soc}->{brom}) {
		$chip .= sprintf("\t.brom_base = 0x%06X,\n", parseAnyInt(socValue($cpu_meta, "brom", 2)->[0]));
		$chip .= "\t.brom = ${cpu}_brom,\n";
		$chip .= "\t.brom_size = sizeof(${cpu}_brom),\n";
	}
	if ($cpu_meta->{soc}->{sram}) {
		my ($sram_base, $sram_size) = map { parseAnyInt($_) } @{socValue($cpu_meta, "sram", 2)};
		$chip .= sprintf("\t.sram_base = 0x%06X,\n", $sram_base);
		$chip .= sprintf("\t.sram_size = 0x%X,\n", $sram_size);
	}
	if ($cpu_meta->{soc}->{xbus_ram}) {
		my ($xbus_ram_base, $xbus_ram_module) = @{socValue($cpu_meta, "xbus_ram", 2)};
		die "Unknown module $xbus_ram_module in $cpu.cfg" if !$realized{$xbus_ram_module};
		$chip .= "\t.xbus_ram_module = ".cString($xbus_ram_module).",\n";
		$chip .= sprintf("\t.xbus_ram_base = 0x%04X,\n", parseAnyInt($xbus_ram_base));
	}
	if (defined($cpu_meta->dspHardwareVersion())) {
		$chip .= sprintf("\t.dsp_hardware_version = 0x%04X,\n", $cpu_meta->dspHardwareVersion());
		$chip .= sprintf("\t.dsp_rom_version = 0x%04X,\n", $cpu_meta->dspRomVersion());
	}
	return "$tables$chip};\n\n";
}

sub genTable {
	my ($type, $var, $rows) = @_;
	return "static const $type $var\[] = {\n".printTable($rows, "\t{ ", " },")."};\n\n";
}

sub getGpioFunctions {
	my ($cpu_meta, $gpio_name, $realized) = @_;
	my @functions;
	for my $alt (@{$cpu_meta->gpios()->{$gpio_name}->{alt}}) {
		next if $alt->{name} !~ /:/;
		my ($module_name, $line) = parseEndpoint($cpu_meta, $alt->{name}, $realized);
		checkGpioLine($cpu_meta, $module_name, $line);
		push @functions, [
			cString($gpio_name).",", "$alt->{id},", cString($module_name).",", cString($line).",",
			"$GPIO_DIRECTIONS{$alt->{flags}},",
			$IDLE_LEVELS{$cpu_meta->{modules}->{$module_name}->{gpio_line_pulls}->{$line} // ""},
		];
	}
	return @functions;
}

sub getDedicatedPins {
	my ($cpu_meta) = @_;
	my @pins;
	for my $pin_name (sort keys %{$cpu_meta->dedicatedPins()}) {
		my ($module_name, $line) = split(/:/, $cpu_meta->dedicatedPins()->{$pin_name});
		checkGpioLine($cpu_meta, $module_name, $line);
		push @pins, [cString($pin_name).",", cString($module_name).",", cString($line)];
	}
	return @pins;
}

sub checkGpioLine {
	my ($cpu_meta, $module_name, $line) = @_;
	my $module = $cpu_meta->{modules}->{$module_name} or die "Unknown module $module_name in $cpu_meta->{name}.cfg";
	die "GPIO line $line not found in $module_name" if !grep { $_ eq $line } @{$module->{gpio_lines}};
}

sub genBrom {
	my ($cpu_meta) = @_;
	my $file = getDataDir()."/".socValue($cpu_meta, "brom", 2)->[1];
	open my $fp, "<:raw", $file or die "open($file): $!";
	my $image = do { local $/; <$fp> };
	close $fp;
	die "$file is empty" if !length($image);

	my $str = "static const uint8_t $cpu_meta->{name}_brom[] = {\n";
	for my $line (unpack("(a16)*", $image)) {
		$str .= "\t".join(", ", map { sprintf("0x%02X", $_) } unpack("C*", $line)).",\n";
	}
	return "$str};\n\n";
}

# The registers with a fixed value: .constant <module> <register> <value>.
sub getConstants {
	my ($cpu_meta) = @_;
	my @constants;
	for my $constant (@{$cpu_meta->{soc_wiring}->{constant} // []}) {
		my ($module_name, $register, $value) = @$constant;
		my $module = $cpu_meta->{modules}->{$module_name} or die "Invalid .constant in $cpu_meta->{name}.cfg: @$constant";
		my ($place) = grep { $_->{name} eq $register } @{$cpu_meta->getPlacement($module)};
		die "Invalid .constant in $cpu_meta->{name}.cfg: @$constant" if !$place || !defined($value);
		push @constants, [
			cString("$module_name.$register").",",
			sprintf("0x%04X,", $place->{address}),
			sprintf("0x%04X", parseAnyInt($value)),
		];
	}
	return @constants;
}

sub getRegisters {
	my ($cpu_meta, $module) = @_;
	my $placement = $cpu_meta->getPlacement($module);
	die "No registers of $module->{name} are placed in $cpu_meta->{name}.cfg" if !@$placement;
	return map {
		my $size = $_->{region} ? sprintf(", 0x%X", $_->{region}->{end} - $_->{region}->{start}) : "";
		[sprintf("0x%04X,", $_->{offset}), sprintf("0x%04X", $_->{address}).$size]
	} @$placement;
}

1;
