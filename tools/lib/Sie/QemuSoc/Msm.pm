package Sie::QemuSoc::Msm;

use warnings;
use strict;
use Sie::QemuSoc;
use Sie::Utils;

# The SoC table in hw/qcom/soc/msm6250.
sub generate {
	my ($qemu_root, @cpus) = @_;

	my $chips = "#include \"qemu/osdep.h\"\n#include \"chip.h\"\n\n";
	$chips .= genChip($_) for @cpus;
	writeSource("$qemu_root/hw/qcom/soc/msm6250/chips.c", $chips);
}

sub genChip {
	my ($cpu_meta) = @_;
	my $cpu = $cpu_meta->{name};
	my $str = "";

	my @modules;
	for my $name (grep { $cpu_meta->{modules}->{$_}->{qemu} && defined($cpu_meta->{modules}->{$_}->{base}) } @{$cpu_meta->getModuleNames()}) {
		my $module = $cpu_meta->{modules}->{$name};
		my $var = lc("${cpu}_$name");
		my @irqs = map { $module->{irqs}->{$_} } grep { exists $module->{irqs}->{$_} } @{$module->{irqs_needed}};
		$str .= "static const int ${var}_irqs[] = { ".join(", ", @irqs)." };\n\n" if @irqs;
		push @modules, [
			cString($name).",",
			cString($module->{qemu}).",",
			sprintf("0x%08X,", $module->{type} eq 'IP' ? 0 : $module->{id}),
			sprintf("0x%08X,", $module->{base}),
			@irqs ? "${var}_irqs," : "NULL,",
			@irqs ? "ARRAY_SIZE(${var}_irqs)" : "0",
		];
	}
	$str .= "static const Msm6250ChipModule ${cpu}_modules[] = {\n";
	$str .= printTable(\@modules, "\t{ ", " },");
	$str .= "};\n\n";

	my %directions = (I => "PIN_PAD_INPUT", O => "PIN_PAD_OUTPUT", IO => "PIN_PAD_INPUT | PIN_PAD_OUTPUT");
	my @pin_functions;
	for my $name (getSortedKeys($cpu_meta->gpios(), 'id')) {
		my $gpio = $cpu_meta->gpios()->{$name};
		for my $alt (grep { $_->{id} == 1 } @{$gpio->{alt}}) {
			my ($module_name, $line) = split(/:/, $alt->{name});
			my $module = $cpu_meta->{modules}->{$module_name};
			next if !$module || !$module->{qemu} || $module_name =~ /^GPIO/;
			die "GPIO line $line not found in $module_name" if !grep { $_ eq $line } @{$module->{gpio_lines}};
			push @pin_functions, ["$gpio->{id},", cString($module_name).",", cString($line).",", $directions{$alt->{flags}}];
		}
	}
	$str .= "static const Msm6250ChipPinFunction ${cpu}_pin_functions[] = {\n";
	$str .= printTable(\@pin_functions, "\t{ ", " },");
	$str .= "};\n\n";

	my %pulls = (pullup => "UP", pulldown => "DOWN");
	my @gpios;
	for my $name (getSortedKeys($cpu_meta->gpios(), 'id')) {
		my $gpio = $cpu_meta->gpios()->{$name};
		die "GPIO IDs of $cpu.cfg are not consecutive at $name" if $gpio->{id} != @gpios;
		push @gpios, [cString($name).",", "PIN_PAD_PULL_".($gpio->{pull} ? $pulls{$gpio->{pull}} : "NONE")];
	}
	$str .= "static const Msm6250ChipGpio ${cpu}_gpios[] = {\n";
	$str .= printTable(\@gpios, "\t{ ", " },");
	$str .= "};\n\n";

	my @dedicated_pins;
	for my $pin_name (sort keys %{$cpu_meta->dedicatedPins()}) {
		for my $function (split(/,/, $cpu_meta->dedicatedPins()->{$pin_name})) {
			my ($module_name, $line) = split(/:/, $function);
			my $module = $cpu_meta->{modules}->{$module_name};
			die "Unknown module $module_name for pin $pin_name" if !$module;
			die "GPIO line $line not found in $module_name" if !grep { $_ eq $line } @{$module->{gpio_lines}};
			push @dedicated_pins, [cString($pin_name).",", cString($module_name).",", cString($line)];
		}
	}
	$str .= "static const Msm6250ChipDedicatedPin ${cpu}_dedicated_pins[] = {\n";
	$str .= printTable(\@dedicated_pins, "\t{ ", " },");
	$str .= "};\n\n";

	my @windows;
	for my $window (@{$cpu_meta->{soc_wiring}->{window}}) {
		my ($base, $size, $region) = @$window;
		die "Invalid .window in $cpu.cfg: @$window" if @$window != 3 || $region !~ /^(\w+):(\d+)$/;
		push @windows, [
			sprintf("0x%08X,", parseAnyInt($base)),
			sprintf("0x%08X,", parseAnyInt($size)),
			cString($1).",",
			$2,
		];
	}
	$str .= "static const Msm6250ChipWindow ${cpu}_windows[] = {\n";
	$str .= printTable(\@windows, "\t{ ", " },");
	$str .= "};\n\n";

	my @values = map { parseAnyInt($_) } @{socValue($cpu_meta, "sram")};
	die "Invalid .sram in $cpu.cfg" if @values % 2;
	my @sram;
	while (my ($base, $size) = splice(@values, 0, 2)) {
		push @sram, [sprintf("0x%08X,", $base), sprintf("0x%X", $size)];
	}
	$str .= "static const Msm6250ChipSram ${cpu}_sram[] = {\n";
	$str .= printTable(\@sram, "\t{ ", " },");
	$str .= "};\n\n";

	$str .= "const Msm6250Chip ${cpu}_chip = {\n";
	for my $table (qw(modules pin_functions gpios dedicated_pins windows sram)) {
		$str .= "\t.$table = ${cpu}_$table,\n";
		$str .= "\t.${table}_count = ARRAY_SIZE(${cpu}_$table),\n";
	}
	$str .= "};\n\n";
	return $str;
}

1;
