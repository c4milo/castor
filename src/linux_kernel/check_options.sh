# Runs in the container, in the source of Linux. Linux leaves out an option without a message when it does not know it, or
# when another option is missing. This stops the build when .config does not have a line of required.config.
failed=
while read -r line; do
  case $line in
    '#'*)
      name=${line#'# '}
      name=${name%' is not set'}
      if grep -q "^$name=" .config; then
        echo "castor: Linux cannot leave out $name, because another option needs it"
        failed=yes
      elif ! grep -rqE --include='Kconfig*' "^[[:space:]]*(menu)?config ${name#CONFIG_}[[:space:]]*$" .; then
        echo "castor: Linux has no option $name"
        failed=yes
      fi
      ;;
    *)
      if grep -qxF -- "$line" .config; then continue; fi
      echo "castor: Linux does not accept $line. It has no such option, the option does not take this value, or it needs another option"
      failed=yes
      ;;
  esac
done < /castor/required.config
if [ -n "$failed" ]; then exit 1; fi

# The other options of castor, for a person who misses a driver. The last container prints /notes after the build.
grep '^CONFIG_' /castor/kernel.config | while read -r line; do
  if ! grep -qxF -- "$line" .config; then echo "castor: note: Linux leaves out $line, because it does not know it or another option is off"; fi
done > /notes
