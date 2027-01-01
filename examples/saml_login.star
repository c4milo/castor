# A role that the engineers of a company assume in a browser, after they sign in at the SAML provider of the company.

project(name = "saml-login")

production = aws.account(name = "production", id = "222222222222")

# The provider gives this XML. The certificate is public. The one here is not real.
metadata = """<EntityDescriptor xmlns="urn:oasis:names:tc:SAML:2.0:metadata" entityID="https://login.example.com/saml">
<IDPSSODescriptor protocolSupportEnumeration="urn:oasis:names:tc:SAML:2.0:protocol">
<KeyDescriptor use="signing"><KeyInfo xmlns="http://www.w3.org/2000/09/xmldsig#"><X509Data><X509Certificate>
oJuPHPTOrtID3rg53SBdfG5f5LnfydX33Y9ZfglOVfy3ChTuHhXXqpS9gQ7Ab0y3
IotIpW28Ls8QOTInrJydyUOIH9elVFLhKgkQdHa+8rLsMWgv3lYZF5Uv94p6it7/
X7FnnghnQFm3LicdiQLBGhJ7tTAbBV3Hf6A5Mq2lalaETswIFk4uqydjSpre4a+m
yuumEiY8oD40Uo5/FCkzYj/ELArGV5C6CeGk43qtFcGES2nE1UzCZLwtrba7cPU7
Xnu1uNGqOHXE/78lRDO9n3S0+j7XmfY+JxQggfRjHIt5hbDIuFjnf1fG1AOzFa3g
DBhChWtQWozHxF40OUl3JNfPvMSjwYyz1Ptcg5qgH/gp8jlOuS0N7ZJHuNcYjr3a
+CxkjfL7IQ8gW/vr//mlOMrZ9FslijAAuEkhdesHW4YFICIODxK7hHtXrUuz3+kI
Deud2O6cuSnyrGw+va18MADvd9CGRLFeYc1W1nyC8HmM8+u9rN393W8TZz+UX1I8
ieE6uyCpGZPRRrvRET9UFY7XTVqKXGEJpDrrHIw0lP4kCkI3T6gdJFCGOCgqQWxG
k8/4ECBjLF6ozcc7tN7TJSB2WzpDUFsjl6Bzfn9rpFQFu18EUL166EPs8LCllpj9
podWu2ZXbgGGZfLUxVl+XuuVOrWvEmIwi/QrwarwVRuWphCu43Na1mbXpAoPAwSY
raLG6fM2KjV6Qgw6aJkcdLfuhrx9FE4icF2RbeV3v3L+NyKTrG/Idn0kgnjpzqy7
</X509Certificate></X509Data></KeyInfo></KeyDescriptor>
<SingleSignOnService Binding="urn:oasis:names:tc:SAML:2.0:bindings:HTTP-POST" Location="https://login.example.com/saml/sso"/>
</IDPSSODescriptor>
</EntityDescriptor>
"""

login = aws.iam_saml_provider(
    name                   = "login",
    account                = production,
    saml_metadata_document = metadata,
)

# The condition refuses an assertion that the provider made for another application.
aws.iam_role(
    name                = "engineer",
    account             = production,
    assume_role_policy  = [Statement(
        actions    = ["sts:AssumeRoleWithSAML"],
        principals = [Principal(saml_provider = login)],
        conditions = {"StringEquals": {"SAML:aud": ["https://signin.aws.amazon.com/saml"]}},
    )],
    managed_policy_arns = ["arn:aws:iam::aws:policy/ReadOnlyAccess"],
)
